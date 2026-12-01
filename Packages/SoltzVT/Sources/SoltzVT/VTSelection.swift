// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GhosttyVt

/// A point of the surface a terminal is drawn on: from its top left corner, in the pixels the cell size given to
/// `resize` is in. The library is told where the pointer is by the pixel and not by the cell: a drag takes a cell in
/// from six tenths of its width on, and a program may ask for the mouse by the pixel.
public struct VTPoint: Equatable, Sendable {
    public var x, y: Double
    public init(x: Double, y: Double) { (self.x, self.y) = (x, y) }
}

extension VTTerminal {
    /// One of the library's readings of the terminal; `value` is what it is where the library has none.
    func reading<T: BitwiseCopyable>(_ data: GhosttyTerminalData, _ value: T) -> T {
        var value = value
        ghostty_terminal_get(raw, data, &value)
        return value
    }

    /// The grid, and a cell's size in pixels. A terminal never told its cell size has cells of one pixel.
    var grid: (columns: Int, rows: Int, cellWidth: Int, cellHeight: Int) {
        let columns = max(1, Int(reading(GHOSTTY_TERMINAL_DATA_COLS, UInt16(0))))
        let rows = max(1, Int(reading(GHOSTTY_TERMINAL_DATA_ROWS, UInt16(0))))
        return (columns, rows, max(1, Int(reading(GHOSTTY_TERMINAL_DATA_WIDTH_PX, UInt32(0))) / columns),
                max(1, Int(reading(GHOSTTY_TERMINAL_DATA_HEIGHT_PX, UInt32(0))) / rows))
    }

    /// The cell of the viewport under a point: row 0 is the top line. Outside the grid it is the nearest cell.
    public func cell(at point: VTPoint) -> (column: Int, row: Int) {
        let grid = grid
        func place(_ pixel: Double, _ size: Int, _ count: Int) -> Int {
            Int(min(max(0, (pixel / Double(size)).rounded(.down)), Double(count - 1)))
        }
        return (place(point.x, grid.cellWidth, grid.columns), place(point.y, grid.cellHeight, grid.rows))
    }

    /// The library's own word for a cell of the viewport. Good until the terminal next changes, and no longer.
    func reference(column: Int, row: Int) -> GhosttyGridRef? {
        var point = GhosttyPoint()
        point.tag = GHOSTTY_POINT_TAG_VIEWPORT
        point.value.coordinate = GhosttyPointCoordinate(x: UInt16(clamping: column), y: UInt32(clamping: row))
        var reference = GhosttyGridRef()
        return ghostty_terminal_grid_ref(raw, point, &reference) == GHOSTTY_SUCCESS ? reference : nil
    }

    func reference(at point: VTPoint) -> GhosttyGridRef? {
        let cell = cell(at: point)
        return reference(column: cell.column, row: cell.row)
    }

    /// The selection there is now, as the library tells it: good until the terminal next changes.
    private var selection: GhosttySelection? {
        var selection = GhosttySelection()
        return ghostty_terminal_get(raw, GHOSTTY_TERMINAL_DATA_SELECTION, &selection) == GHOSTTY_SUCCESS ? selection : nil
    }

    /// Makes it the terminal's selection, which the terminal then keeps on its text as that scrolls; nil for none.
    func select(_ selection: GhosttySelection?) {
        if var selection {
            ghostty_terminal_set(raw, GHOSTTY_TERMINAL_OPT_SELECTION, &selection)
        } else {
            ghostty_terminal_set(raw, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
        }
    }

    public var hasSelection: Bool { selection != nil }

    public func clearSelection() { select(nil) }

    /// Everything there is: the screen and the scrollback behind it.
    public func selectAll() {
        var all = GhosttySelection()
        select(ghostty_terminal_select_all(raw, &all) == GHOSTTY_SUCCESS ? all : nil)
    }

    /// What is selected, as a terminal copies it: rows without their trailing blanks, a line the screen wrapped in
    /// one piece. Nil with nothing selected.
    public func selectedText() -> String? {
        guard var selection else { return nil }
        var made: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &made, raw) == GHOSTTY_SUCCESS, let formatter = made else { return nil }
        defer { ghostty_formatter_free(formatter) }
        var unwrap = true // plain text and trimmed rows are the formatter's own defaults
        guard ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap) == GHOSTTY_SUCCESS,
              ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection) == GHOSTTY_SUCCESS else { return nil }
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_formatter_format_alloc(formatter, nil, &bytes, &count) == GHOSTTY_SUCCESS, let bytes else { return nil }
        defer { ghostty_free(nil, bytes, count) }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }

    // MARK: Scrollback

    private func scroll(_ tag: GhosttyTerminalScrollViewportTag, by rows: Int = 0) {
        var how = GhosttyTerminalScrollViewport()
        how.tag = tag
        how.value.delta = rows
        ghostty_terminal_scroll_viewport(raw, how)
    }

    /// Moves the viewport through the scrollback: up, to earlier lines, for fewer than none. It stops at either end.
    public func scroll(rows: Int) { scroll(GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA, by: rows) }
    public func scrollToTop() { scroll(GHOSTTY_TERMINAL_SCROLL_VIEWPORT_TOP) }
    public func scrollToBottom() { scroll(GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM) }

    /// The viewport shows the screen the program writes on, and follows it; false while it is up in the scrollback.
    public var isAtBottom: Bool { reading(GHOSTTY_TERMINAL_DATA_VIEWPORT_ACTIVE, true) }

    /// How many rows there are above the screen. None in the alternate screen.
    public var scrollbackRows: Int { reading(GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, 0) }

    // MARK: Links

    /// The address a program put on a cell of the viewport (OSC 8), as the program wrote it: a host's word, to be
    /// checked before anything opens it. Nil for a cell with none.
    public func hyperlink(column: Int, row: Int) -> String? {
        guard var cell = reference(column: column, row: row) else { return nil }
        var count = 0
        // Asked for no bytes, the library answers with how many there are: out of space for a link, success for none.
        guard ghostty_grid_ref_hyperlink_uri(&cell, nil, 0, &count) == GHOSTTY_OUT_OF_SPACE, count > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: count)
        guard ghostty_grid_ref_hyperlink_uri(&cell, &bytes, bytes.count, &count) == GHOSTTY_SUCCESS else { return nil }
        return String(decoding: bytes.prefix(count), as: UTF8.self)
    }
}

/// A selection as the pointer makes it: a press, a drag and a release, which the library turns into what a terminal
/// selects (its `GhosttySelectionGesture`). It keeps where the button went down on the text itself, so output that
/// scrolls the screen in the middle of a drag does not move the selection's start. For the terminal's own thread.
public final class VTGesture {
    /// Held, not borrowed: the library needs the terminal alive to let go of what the gesture keeps in it.
    private let terminal: VTTerminal
    private let raw: GhosttySelectionGesture
    private var pressed, dragged, released: GhosttySelectionGestureEvent?

    public init?(_ terminal: VTTerminal) {
        var made: GhosttySelectionGesture?
        guard ghostty_selection_gesture_new(nil, &made) == GHOSTTY_SUCCESS, let made else { return nil }
        (self.terminal, raw) = (terminal, made)
        // From here a failure runs `deinit`, which frees what was made.
        // A press with no time is never a second click to the library; these all have the same one, so each is.
        var time: UInt64 = 0
        guard ghostty_selection_gesture_event_new(nil, &pressed, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_PRESS) == GHOSTTY_SUCCESS,
              ghostty_selection_gesture_event_new(nil, &dragged, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_DRAG) == GHOSTTY_SUCCESS,
              ghostty_selection_gesture_event_new(nil, &released, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_RELEASE) == GHOSTTY_SUCCESS,
              ghostty_selection_gesture_event_set(pressed, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_TIME_NS, &time) == GHOSTTY_SUCCESS
        else { return nil }
    }

    deinit {
        ghostty_selection_gesture_event_free(released)
        ghostty_selection_gesture_event_free(dragged)
        ghostty_selection_gesture_event_free(pressed)
        ghostty_selection_gesture_free(raw, terminal.raw)
    }

    /// Where the pointer is, for one of the events. False for a point the terminal has no cell under.
    private func place(_ event: GhosttySelectionGestureEvent?, at point: VTPoint) -> Bool {
        guard var cell = terminal.reference(at: point) else { return false }
        var position = GhosttySurfacePosition(x: point.x, y: point.y)
        ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, &position)
        return ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &cell) == GHOSTTY_SUCCESS
    }

    /// The button went down. `clicks` is the system's count of them, which is the user's own setting: one takes the
    /// selection away and is where a drag starts, two take the word under the pointer, three or more its line.
    public func press(at point: VTPoint, clicks: Int = 1) {
        // The library counts clicks by its own clock; the system has counted already. So it starts from none and is
        // given this press as often as the system counted.
        ghostty_selection_gesture_reset(raw, terminal.raw)
        guard place(pressed, at: point) else { return }
        var selection = GhosttySelection()
        var found = GHOSTTY_NO_VALUE
        for _ in 0 ..< min(max(1, clicks), 3) { found = ghostty_selection_gesture_event(raw, terminal.raw, pressed, &selection) }
        terminal.select(found == GHOSTTY_SUCCESS ? selection : nil)
    }

    /// The pointer moved with the button held: the selection runs from where the button went down to here, by the
    /// cell, the word or the line as that press was. `rectangle` selects a block. Nothing without a press before it.
    public func drag(to point: VTPoint, rectangle: Bool = false) {
        var clicks: UInt8 = 0
        ghostty_selection_gesture_get(raw, terminal.raw, GHOSTTY_SELECTION_GESTURE_DATA_CLICK_COUNT, &clicks)
        guard clicks > 0, place(dragged, at: point) else { return }
        let grid = terminal.grid
        var geometry = GhosttySelectionGestureGeometry(columns: UInt32(grid.columns), cell_width: UInt32(grid.cellWidth),
                                                       padding_left: 0, screen_height: UInt32(grid.rows * grid.cellHeight))
        var rectangle = rectangle
        ghostty_selection_gesture_event_set(dragged, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY, &geometry)
        ghostty_selection_gesture_event_set(dragged, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_RECTANGLE, &rectangle)
        var selection = GhosttySelection()
        // No selection is an answer too: a drag back onto where it started selects nothing.
        terminal.select(ghostty_selection_gesture_event(raw, terminal.raw, dragged, &selection) == GHOSTTY_SUCCESS ? selection : nil)
        // shortcut: a drag held past the top or the bottom does not scroll on by itself; when it should, a timer
        // sends the library's autoscroll tick while GHOSTTY_SELECTION_GESTURE_DATA_AUTOSCROLL says up or down.
    }

    /// The button came up. True for a click: the pointer never left the cell the button went down on.
    @discardableResult
    public func release(at point: VTPoint) -> Bool {
        guard place(released, at: point) else { return false }
        ghostty_selection_gesture_event(raw, terminal.raw, released, nil)
        var moved = true
        ghostty_selection_gesture_get(raw, terminal.raw, GHOSTTY_SELECTION_GESTURE_DATA_DRAGGED, &moved)
        return !moved
    }
}
