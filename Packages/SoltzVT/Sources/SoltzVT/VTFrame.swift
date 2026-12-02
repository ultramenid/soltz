// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GhosttyVt

public struct VTColor: Equatable, Sendable {
    public var red, green, blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        (self.red, self.green, self.blue) = (red, green, blue)
    }
}

public struct VTCursor: Equatable, Sendable {
    public enum Style: Sendable { case block, hollow, bar, underline }
    public var column, row: Int
    public var style: Style
}

/// One cell with something to draw in it: text, a background of its own, or both.
public struct VTCell: Sendable {
    public var column: Int
    /// Its grapheme; empty for a cell that only has a background.
    public var text: String
    /// Nil is the terminal's own.
    public var foreground, background: VTColor?
    public var bold = false, italic = false, faint = false, inverse = false, invisible = false
    /// How it is underlined, as the program asked (SGR 4:0 to 4:5; the numbers are the library's).
    public enum Underline: UInt8, Sendable { case none, single, double, curly, dotted, dashed }
    public var underline = Underline.none
    /// Nil is the text's.
    public var underlineColor: VTColor?
    public var underlined: Bool { underline != .none }
    public var struckThrough = false, overlined = false
    /// Two columns wide: the glyph is drawn over this cell and the next.
    public var wide = false
    public var selected = false
}

/// What there is to draw of a terminal: a copy taken while the terminal is the caller's alone (`update`), and read
/// afterwards with the terminal free again for its program. It says how much changed since it was last drawn, so that
/// a frame nothing changed in is not drawn and a frame a line changed in is put together again for that line only.
/// For one thread at a time, as the terminal is.
public final class VTFrame {
    public enum Dirty: Sendable { case clean, partial, full }

    let raw: GhosttyRenderState
    private var rowsIn: GhosttyRenderStateRowIterator?
    private var cellsIn: GhosttyRenderStateRowCells?
    var imagesIn: GhosttyRenderStateImageIterator?
    /// The images on screen, in the order they are drawn (`VTImages`), and whether the list or the pixels of one of
    /// them changed since `clean`: the library's generation of the list, as it was drawn and as it is now.
    public internal(set) var images: [VTImage] = []
    public internal(set) var imagesChanged = false
    var seenImages: UInt64?, placed: UInt64 = 0

    public private(set) var columns = 0, rows = 0
    public private(set) var foreground = VTColor(red: 255, green: 255, blue: 255)
    public private(set) var background = VTColor(red: 0, green: 0, blue: 0)
    /// The cursor's own colour, when the terminal has one (a setting, or a program's OSC 12). Nil is the foreground.
    public private(set) var cursorColor: VTColor?
    /// Nil while the cursor is hidden or scrolled out of view.
    public private(set) var cursor: VTCursor?
    /// Where the cursor is, shown or hidden: where typing lands, and so where an input method composes. Nil while
    /// it is scrolled out of view.
    public private(set) var caret: (column: Int, row: Int)?
    /// The terminal's modes say the cursor blinks. The view keeps the time.
    public private(set) var cursorBlinks = false
    /// Kept whole for its palette: an underline's colour may be a place in it.
    private var colors = GhosttyRenderStateColors()

    public init?() {
        var made: GhosttyRenderState?
        guard ghostty_render_state_new(nil, &made) == GHOSTTY_SUCCESS, let made else { return nil }
        raw = made
        guard ghostty_render_state_row_iterator_new(nil, &rowsIn) == GHOSTTY_SUCCESS,
              ghostty_render_state_row_cells_new(nil, &cellsIn) == GHOSTTY_SUCCESS,
              ghostty_render_state_image_iterator_new(nil, &imagesIn) == GHOSTTY_SUCCESS else { return nil } // `deinit` frees
    }

    deinit {
        ghostty_render_state_image_iterator_free(imagesIn)
        ghostty_render_state_row_cells_free(cellsIn)
        ghostty_render_state_row_iterator_free(rowsIn)
        ghostty_render_state_free(raw)
    }

    /// Takes the terminal's present state. The terminal must not be written to meanwhile.
    public func update(from terminal: VTTerminal) -> Dirty {
        guard ghostty_render_state_update(raw, terminal.raw) == GHOSTTY_SUCCESS else { return .clean }
        var wide: UInt16 = 0, high: UInt16 = 0
        ghostty_render_state_get(raw, GHOSTTY_RENDER_STATE_DATA_COLS, &wide)
        ghostty_render_state_get(raw, GHOSTTY_RENDER_STATE_DATA_ROWS, &high)
        (columns, rows) = (Int(wide), Int(high))

        colors.size = MemoryLayout<GhosttyRenderStateColors>.size
        if ghostty_render_state_get(raw, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors) == GHOSTTY_SUCCESS {
            foreground = VTColor(colors.foreground)
            background = VTColor(colors.background)
            cursorColor = colors.cursor_has_value ? VTColor(colors.cursor) : nil
        }

        var at = GhosttyRenderStateCursor()
        at.size = MemoryLayout<GhosttyRenderStateCursor>.size
        (cursor, caret, cursorBlinks) = (nil, nil, false)
        if ghostty_render_state_get(raw, GHOSTTY_RENDER_STATE_DATA_CURSOR, &at) == GHOSTTY_SUCCESS, at.viewport_has_value {
            caret = (Int(at.viewport_x), Int(at.viewport_y))
            cursorBlinks = at.blinking
        }
        if let caret, at.visible {
            let style: VTCursor.Style = switch at.visual_style {
            case GHOSTTY_CURSOR_STYLE_BAR: .bar
            case GHOSTTY_CURSOR_STYLE_UNDERLINE: .underline
            case GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW: .hollow
            default: .block
            }
            cursor = VTCursor(column: caret.column, row: caret.row, style: style)
        }

        readImages()
        var dirty = GHOSTTY_RENDER_STATE_DIRTY_FALSE
        ghostty_render_state_get(raw, GHOSTTY_RENDER_STATE_DATA_DIRTY, &dirty)
        return dirty == GHOSTTY_RENDER_STATE_DIRTY_FULL ? .full : dirty == GHOSTTY_RENDER_STATE_DIRTY_PARTIAL ? .partial : .clean
    }

    /// Each row to put together again, top to bottom: every row, or only those that changed since `clean` and those
    /// of `extra` (rows nothing was written in that are drawn another way all the same: where the cursor came to,
    /// or left). `row` gets the row's place and its cells that have something to draw.
    public func eachRow(dirtyOnly: Bool, also extra: Set<Int> = [], _ row: (_ y: Int, _ cells: [VTCell]) -> Void) {
        guard ghostty_render_state_get(raw, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &rowsIn) == GHOSTTY_SUCCESS else { return }
        var y: UInt16 = 0
        var index = 0
        var cells: [VTCell] = []
        while true {
            if dirtyOnly, extra.isEmpty {
                guard ghostty_render_state_row_iterator_next_dirty(rowsIn, &y) else { break }
            } else if dirtyOnly {
                guard ghostty_render_state_row_iterator_next(rowsIn) else { break }
                y = UInt16(index)
                index += 1
                var dirty = false
                ghostty_render_state_row_get(rowsIn, GHOSTTY_RENDER_STATE_ROW_DATA_DIRTY, &dirty)
                guard dirty || extra.contains(Int(y)) else { continue }
            } else {
                guard ghostty_render_state_row_iterator_next(rowsIn) else { break }
                y = UInt16(index)
                index += 1
            }
            cells.removeAll(keepingCapacity: true)
            // What is selected of a row is asked once for the row, not of each of its cells.
            var chosen = GhosttyRenderStateRowSelection()
            chosen.size = MemoryLayout<GhosttyRenderStateRowSelection>.size
            let some = ghostty_render_state_row_get(rowsIn, GHOSTTY_RENDER_STATE_ROW_DATA_SELECTION, &chosen) == GHOSTTY_SUCCESS
            if ghostty_render_state_row_get(rowsIn, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &cellsIn) == GHOSTTY_SUCCESS {
                var column = 0
                while ghostty_render_state_row_cells_next(cellsIn) {
                    let selected = some && column >= Int(chosen.start_x) && column <= Int(chosen.end_x)
                    if let cell = cell(at: column, selected: selected) { cells.append(cell) }
                    column += 1
                }
            }
            row(Int(y), cells)
        }
    }

    /// The cell the cell reader stands on, or nil for one with nothing to draw (blank, or the second half of a wide one).
    private func cell(at column: Int, selected: Bool) -> VTCell? {
        var length: UInt32 = 0
        ghostty_render_state_row_cells_get(cellsIn, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_LEN, &length)
        var styled = false
        ghostty_render_state_row_cells_get(cellsIn, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_HAS_STYLING, &styled)

        var cell = VTCell(column: column, text: "")
        cell.selected = selected
        if length > 0 {
            var raw: GhosttyCell = 0
            var width = GHOSTTY_CELL_WIDE_NARROW
            var point: UInt32 = 0
            if ghostty_render_state_row_cells_get(cellsIn, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw) == GHOSTTY_SUCCESS {
                ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &width)
                ghostty_cell_get(raw, GHOSTTY_CELL_DATA_CODEPOINT, &point)
            }
            cell.wide = width == GHOSTTY_CELL_WIDE_WIDE
            // A blank is a cell like any other to the terminal; here it is a glyph nobody has to draw.
            if length == 1, let scalar = Unicode.Scalar(point) {
                // Nearly every cell: one scalar, which the cell itself has, with no list to fill.
                if point != 0x20 { cell.text = String(scalar) }
            } else {
                // A grapheme of more than these is cut short: a base and fifteen marks is past any real text.
                withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 16) { points in
                    var buffer = GhosttyCodepointBuffer(ptr: points.baseAddress, cap: points.count, len: 0)
                    ghostty_render_state_row_cells_get(cellsIn, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF, &buffer)
                    var scalars = String.UnicodeScalarView()
                    for point in points.prefix(min(buffer.len, points.count)) { Unicode.Scalar(point).map { scalars.append($0) } }
                    cell.text = String(scalars)
                }
            }
        }
        // A colour of its own is its style's, or, behind a cell without text, the one it was erased in (a line
        // cleared to its end in a colour has no style): plain text is asked for neither.
        var color = GhosttyColorRgb()
        if styled, ghostty_render_state_row_cells_get(cellsIn, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &color) == GHOSTTY_SUCCESS {
            cell.foreground = VTColor(color)
        }
        if styled || length == 0, ghostty_render_state_row_cells_get(cellsIn, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &color) == GHOSTTY_SUCCESS {
            cell.background = VTColor(color)
        }
        if styled {
            var style = GhosttyStyle()
            ghostty_render_state_row_cells_get(cellsIn, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style)
            func has(_ flag: Int32) -> Bool { style.flags & GhosttyStyleFlags(1 << flag) != 0 }
            // The flags' places in `GhosttyStyleFlags` (style.h): the header gives them as macros Swift does not import.
            (cell.bold, cell.italic, cell.faint) = (has(0), has(1), has(2))
            (cell.inverse, cell.invisible, cell.struckThrough, cell.overlined) = (has(4), has(5), has(6), has(7))
            // A kind this does not know yet is still an underline.
            cell.underline = VTCell.Underline(rawValue: UInt8((style.flags >> 8) & 0x7)) ?? .single
            switch Int(style.underline_color.tag) {
            case Int(GHOSTTY_STYLE_COLOR_RGB.rawValue): cell.underlineColor = VTColor(style.underline_color.value.rgb)
            case Int(GHOSTTY_STYLE_COLOR_PALETTE.rawValue):
                cell.underlineColor = withUnsafeBytes(of: &colors.palette) {
                    VTColor($0.load(fromByteOffset: Int(style.underline_color.value.palette) * 3, as: GhosttyColorRgb.self))
                }
            default: break
            }
        }
        let marked = cell.background != nil || cell.selected || cell.underlined || cell.struckThrough || cell.overlined || cell.inverse
        return cell.text.isEmpty && !marked ? nil : cell
    }

    /// Everything here has been drawn: the next `update` reports only what changes after it.
    public func clean() {
        ghostty_render_state_clean(raw)
        (seenImages, imagesChanged) = (placed, false)
    }

    /// How many cells a grapheme takes once the terminal has it, by the terminal's own rule: what text an input
    /// method is still composing is laid out by.
    public static func width(of grapheme: Character) -> Int {
        let points = grapheme.unicodeScalars.map(\.value)
        var width: UInt8 = 1
        _ = ghostty_unicode_grapheme_width(points, points.count, &width)
        return Int(width)
    }
}

private extension VTColor {
    init(_ color: GhosttyColorRgb) { self.init(red: color.r, green: color.g, blue: color.b) }
}
