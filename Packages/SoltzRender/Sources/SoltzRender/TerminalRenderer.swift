// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Metal
import SoltzVT

/// Draws a terminal's frame (`VTFrame`) with Metal: one rectangle for each background, glyph and line, all in one
/// draw call. What it has to put together for a frame is the lines that changed (`prepare`); a line that did not
/// keeps the rectangles it had. Where no cell has a background of its own nothing is drawn, so what is behind the
/// terminal shows through. What costs to make it shares with every other renderer in the process
/// (`RenderResources`): the pipeline, and the glyphs of its font. So they are all the main thread's: two threads
/// would be drawing glyphs into one atlas.
@MainActor
public final class TerminalRenderer {
    /// One rectangle, as the shader reads it: where (pixels), what of the atlas, which colour, and what it is.
    private struct Instance: Equatable {
        var rect: SIMD4<Float>
        var uv = SIMD4<Float>(repeating: 0)
        var color: SIMD4<Float>
        /// To the shader, 0 a plain rectangle, 1 a glyph, 2 a glyph with colours of its own. Then, for a cell's own
        /// glyph, its column and how many cells it takes: what the cursor finds the glyph under it by.
        var kind = SIMD4<Float>(repeating: 0)
    }

    /// A line's rectangles: what is behind its text, and its text and lines.
    private struct Row {
        var backs: [Instance] = [], marks: [Instance] = []
        /// It has signs the font joins: drawn joined, or apart for the cursor on them.
        var joins = false
        /// Its selected columns, if it has any.
        var chosen: ClosedRange<Int>?
    }
    /// Where the cursor was when the lines were last put together (row, column; none hidden), and whether the line
    /// being put together has signs the font joins.
    private var cursorAt: [Int] = []
    private var joining = false
    /// What is selected swells a little as the light of a copy crosses it: about this point (x, y), by this much (z).
    private var swell = SIMD3<Float>(0, 0, 1)

    public let device: MTLDevice
    /// A cell, in pixels.
    public let cell: CGSize
    /// How much of its colour dimmed text keeps (the shipped engine's `faint-opacity`).
    public var faint: Float = 0.75
    /// The colours of selected text: what is behind it, and the text. Nil is the terminal's own two having changed
    /// places, which is what the shipped engine does without a setting. Like `faint`, it is read as a line is put
    /// together: a change shows once every line has been (`prepare` with `.full`).
    public var selection: (background: VTColor, text: VTColor)?
    /// False leaves the cursor out of what `draw` draws, as in the dark half of a blink. The view keeps the time.
    public var cursorVisible = true
    /// A block cursor is drawn as its outline: in a terminal without the keys. Taken by the next `prepare`.
    public var cursorHollow = false
    /// How far a band of light has come across what is selected, 0 to 1: what confirms a copy. Nil for none. Taken
    /// by the next `prepare`; the view keeps the time.
    public var shine: Float?
    /// Text an input method is composing: drawn where typing lands, underlined, in the cursor's place. Taken by
    /// the next `prepare`.
    public var preedit = ""

    let shared: RenderResources
    let atlas: GlyphAtlas
    /// The baseline from a cell's top, and a line's thickness.
    private let baseline, stroke: Float
    /// The atlas's `generation` the rows were put together in.
    private var generation = 0
    private var rows: [Row] = []
    /// A row's rectangles are put together here and compared with what the row had: its arrays are kept, not made anew.
    private var spare = Row()
    /// The cursor, or the text being composed: after every row. `blinking` of them are the cursor's.
    private var tail: [Instance] = []
    private var blinking = 0
    /// What of the tail was last seen, and how what is selected swelled then: what the next `prepare` compares with.
    private var seenTail: [Instance] = []
    private var seenSwell = SIMD3<Float>(0, 0, 1)
    // Two, taken in turn: the last frame's may still be read by the GPU while this one's is written.
    private var buffers: [MTLBuffer?] = [nil, nil]
    private var turn = 0
    /// What the buffer holds: every row's backgrounds (`backs`), then their text and the tail (to `text`), then one
    /// rectangle for each image, in `images`' order.
    private var backs = 0, text = 0
    /// The images on screen, in the order they are drawn, and a texture for each, kept for as long as the image is
    /// on screen with the same pixels (its generation).
    private var images: [VTImage] = []
    private var textures: [UInt32: (generation: UInt64, texture: MTLTexture)] = [:]

    /// Compiles the shaders, which every renderer of the process then has: a few tens of milliseconds the first
    /// pane does not wait for if an app calls this at launch. From any thread.
    public nonisolated static func warm() {
        if let device = MTLCreateSystemDefaultDevice() { _ = RenderResources.shared(for: device) }
    }

    /// `scale` is the display's: the font is drawn at `pointSize` times it, and everything here is in pixels.
    /// `fontName` is a font's or a family's. `lineHeight` is how many of the font's own a cell is high: the text
    /// stays in the middle of a taller one.
    public convenience init?(device: MTLDevice? = MTLCreateSystemDefaultDevice(), fontName: String? = nil, pointSize: CGFloat = 13,
                             scale: CGFloat = 2, lineHeight: CGFloat = 1) {
        guard let device, let shared = RenderResources.shared(for: device),
              let atlas = shared.atlas(fontName: fontName, size: pointSize * scale) else { return nil }
        self.init(shared: shared, atlas: atlas, lineHeight: lineHeight)
    }

    init(shared: RenderResources, atlas: GlyphAtlas, lineHeight: CGFloat = 1) {
        (self.shared, self.atlas, device) = (shared, atlas, shared.device)
        cell = CGSize(width: atlas.cell.width, height: max(1, (atlas.cell.height * lineHeight).rounded()))
        baseline = Float(((cell.height - atlas.cell.height) / 2).rounded(.down) + atlas.ascent)
        stroke = Float(atlas.stroke)
    }

    /// Takes what changed in the frame: every line when it says all of it did, or its size has, the dirty ones
    /// otherwise. Before every `draw`, also of a frame nothing changed in (`.clean`, which costs little): the
    /// cursor and composed text are taken here, and so is the news that another pane's text made the atlas start
    /// over, after which every line is put together again.
    ///
    /// It returns the lines whose pixels are not what they were: a program writes lines again as they were (an
    /// agent's whole live region, for its spinner), and the library calls each dirty. Empty, the picture last drawn
    /// is still the frame's. A line is in it for what is drawn over it, wherever that came from: a glyph that hangs
    /// into the next line puts that one in too. `cursorVisible` is counted as it is now.
    @discardableResult
    public func prepare(_ frame: VTFrame, dirty: VTFrame.Dirty) -> IndexSet {
        var changed = IndexSet()
        if rows.count != frame.rows { changed.insert(integersIn: 0 ..< frame.rows) }
        var all = dirty == .full || rows.count != frame.rows || generation != atlas.generation
        // Twice at most: again, with every line, when the atlas ran out of room and was started over. Once only: a
        // second start would leave the lines just put together with slots that are no longer theirs.
        // shortcut: a screen with more glyphs than the atlas holds loses the last of them, and panes that together
        // have more start it over in turn; more textures when one is seen to fill in use.
        // A cursor that only moved dirties no line, yet signs are joined or apart by where it is: the line it left and
        // the one it came to are put together again if they have any.
        let at = frame.cursor.map { [$0.row, $0.column] } ?? []
        var moved: Set<Int> = []
        if at != cursorAt {
            for row in [cursorAt.first, at.first] { if let row, row < rows.count, rows[row].joins { moved.insert(row) } }
            cursorAt = at
        }
        for attempt in 0 ..< 2 {
            if all, rows.count != frame.rows { rows = Array(repeating: Row(), count: frame.rows) }
            if all || dirty == .partial || !moved.isEmpty {
                frame.eachRow(dirtyOnly: !all, also: moved) { y, cells in
                    guard y < rows.count else { return }
                    build(&spare, cells, y: y, in: frame)
                    if spare.backs != rows[y].backs || spare.marks != rows[y].marks {
                        for drawn in [rows[y].backs, rows[y].marks, spare.backs, spare.marks] { touch(drawn, in: &changed) }
                    }
                    swap(&spare, &rows[y])
                }
            }
            buildTail(frame)
            guard atlas.isFull, attempt == 0 else { break }
            atlas.reset()
            all = true
        }
        generation = atlas.generation
        let seen = tail.prefix(tail.count - (cursorVisible ? 0 : blinking))
        if !seen.elementsEqual(seenTail) {
            touch(seenTail, in: &changed)
            touch(seen, in: &changed)
            seenTail.removeAll(keepingCapacity: true)
            seenTail.append(contentsOf: seen)
        }
        // What is selected swells about its middle by a few pixels at most: its lines and two either side, for a
        // glyph that hangs out of them.
        if swell != seenSwell, let top = rows.firstIndex(where: { $0.chosen != nil }), let bottom = rows.lastIndex(where: { $0.chosen != nil }) {
            changed.insert(integersIn: max(0, top - 2) ... min(rows.count - 1, bottom + 2))
        }
        seenSwell = swell

        // Images: the lines under where they were and where they are now, when the list or a picture changed.
        if frame.imagesChanged {
            touch((images + frame.images).map(place), in: &changed)
            images = frame.images
            let shown = Set(images.map(\.id))
            textures = textures.filter { shown.contains($0.key) }
        }

        backs = rows.reduce(0) { $0 + $1.backs.count }
        text = rows.reduce(backs + tail.count) { $0 + $1.marks.count }
        let count = text + images.count
        let stride = MemoryLayout<Instance>.stride
        turn ^= 1
        if count * stride > buffers[turn]?.length ?? 0 {
            buffers[turn] = device.makeBuffer(length: max(count, 1024) * stride * 2, options: .storageModeShared)
        }
        guard let buffer = buffers[turn] else {
            (backs, text, images) = (0, 0, [])
            return changed
        }
        var offset = 0
        func put(_ instances: [Instance]) {
            guard !instances.isEmpty else { return }
            instances.withUnsafeBytes { buffer.contents().advanced(by: offset).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            offset += instances.count * stride
        }
        // Every background before any text: a glyph that hangs into the next line is over that line's background.
        for row in rows { put(row.backs) }
        for row in rows { put(row.marks) }
        put(tail)
        put(images.map(place))
        return changed
    }

    /// An image's rectangle: where it is drawn, and which of its pixels (`uv`, its own pixels, corner to corner).
    private func place(_ image: VTImage) -> Instance {
        let (x, y) = (Float(image.column) * Float(cell.width) + Float(image.offsetX), Float(image.row) * Float(cell.height) + Float(image.offsetY))
        let (left, top) = (Float(image.sourceX), Float(image.sourceY))
        return Instance(rect: SIMD4(x, y, Float(image.width), Float(image.height)),
                        uv: SIMD4(left, top, left + Float(image.sourceWidth), top + Float(image.sourceHeight)),
                        color: SIMD4(repeating: 1), kind: SIMD4(4, 0, 0, 0))
    }

    /// The image's pixels are not those its texture has, or it has none: they are to be handed over (`upload`).
    public func needsPixels(_ image: VTImage) -> Bool { textures[image.id]?.generation != image.generation }

    /// An image's pixels, 4 bytes each, RGBA not premultiplied, into its texture: the one it had when the size is the
    /// same (a browser's next frame), else a new one.
    public func upload(_ image: VTImage, width: Int, height: Int, rgba: UnsafeRawBufferPointer) {
        guard width > 0, height > 0, rgba.count >= width * height * 4, let bytes = rgba.baseAddress else { return }
        var texture = textures[image.id]?.texture
        if texture?.width != width || texture?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
            descriptor.usage = .shaderRead
            texture = device.makeTexture(descriptor: descriptor)
        }
        guard let texture else { return }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: width * 4)
        textures[image.id] = (image.generation, texture)
    }

    /// Puts in `lines` every line from the first the rectangles are over to the last.
    private func touch(_ instances: some Sequence<Instance>, in lines: inout IndexSet) {
        var (least, most) = (Float.infinity, -Float.infinity)
        for instance in instances {
            least = min(least, instance.rect.y)
            most = max(most, instance.rect.y + instance.rect.w)
        }
        let high = Float(cell.height)
        guard least < most else { return }
        let (top, bottom) = (max(0, Int((least / high).rounded(.down))), min(rows.count, Int((most / high).rounded(.up))))
        if top < bottom { lines.insert(integersIn: top ..< bottom) }
    }

    private func build(_ row: inout Row, _ cells: [VTCell], y: Int, in frame: VTFrame) {
        row.backs.removeAll(keepingCapacity: true)
        row.marks.removeAll(keepingCapacity: true)
        let (wide, high) = (Float(cell.width), Float(cell.height))
        let top = Float(y) * high
        joining = false
        row.chosen = nil
        defer { row.joins = joining }
        var joined = 0 // cells whose text the run before them drew
        for (index, cell) in cells.enumerated() {
            // What is selected is marked, for the shader to swell with a copy's light (`swell`).
            let (backsFrom, marksFrom) = (row.backs.count, row.marks.count)
            defer {
                if cell.selected {
                    for at in backsFrom ..< row.backs.count { row.backs[at].kind.w = 1 }
                    for at in marksFrom ..< row.marks.count { row.marks[at].kind.w = 1 }
                }
            }
            let x = Float(cell.column) * wide
            let span = cell.wide ? wide * 2 : wide
            var ink = cell.foreground ?? frame.foreground
            var back = cell.background
            if cell.inverse { (ink, back) = (back ?? frame.background, ink) }
            if cell.selected {
                (ink, back) = (selection?.text ?? frame.background, selection?.background ?? frame.foreground)
                let end = cell.column + (cell.wide ? 1 : 0)
                row.chosen = min(row.chosen?.lowerBound ?? cell.column, cell.column) ... max(row.chosen?.upperBound ?? end, end)
            }
            if let back { row.backs.append(Instance(rect: SIMD4(x, top, span, high), color: back.premultiplied(1))) }
            // Hidden text has no lines either, as in the shipped engine.
            guard !cell.invisible else { continue }
            let alpha = cell.faint ? faint : 1
            let color = ink.premultiplied(alpha)
            // The underline first, under the text: a coloured one is not drawn through a letter's tail. It stays
            // in the cell of a font whose own place for it is lower.
            if cell.underline != .none, let slot = atlas.slot(for: .underline(cell.underline)) {
                let line = cell.underlineColor?.premultiplied(alpha) ?? color
                let under = min(top + baseline + slot.origin.y, top + high - slot.size.y)
                for part in 0 ..< (cell.wide ? 2 : 1) {
                    row.marks.append(Instance(rect: SIMD4(x + Float(part) * wide, under, slot.size.x, slot.size.y), uv: slot.uv, color: line,
                                              kind: SIMD4(1, 0, 0, 0)))
                }
            }
            if cell.overlined { row.marks.append(Instance(rect: SIMD4(x, top, span, stroke), color: color)) }
            if joined > 0 {
                joined -= 1
            } else if let run = run(from: index, in: cells, of: frame, row: y), let slot = atlas.slot(for: .run(run, bold: cell.bold, italic: cell.italic)) {
                joined = run.count - 1
                if slot.size.x > 0 {
                    row.marks.append(Instance(rect: SIMD4(x + slot.origin.x, top + baseline + slot.origin.y, slot.size.x, slot.size.y), uv: slot.uv,
                                              color: color, kind: SIMD4(1, Float(cell.column), Float(run.count), 0)))
                }
            } else if !cell.text.isEmpty, let glyph = glyph(cell.text, bold: cell.bold, italic: cell.italic, wide: cell.wide,
                                                            column: cell.column, top: top, color: color) {
                row.marks.append(glyph)
            }
            if cell.struckThrough { row.marks.append(Instance(rect: SIMD4(x, top + baseline - Float(atlas.strike), span, stroke), color: color)) }
        }
    }

    /// The signs from `cells[index]` on that are drawn as one line of text, for the font to join those it has a
    /// ligature for (`->`, `!=`, `>=`): cells side by side and alike in all but their sign, up to `longest`, and not
    /// under the cursor, where each sign is seen as it was typed. Nil for a sign alone and for anything else.
    private func run(from index: Int, in cells: [VTCell], of frame: VTFrame, row: Int) -> String? {
        func sign(_ cell: VTCell) -> Bool {
            guard cell.text.utf8.count == 1, let byte = cell.text.utf8.first, !cell.wide, !cell.invisible else { return false }
            return byte > 0x20 && byte < 0x7F && !(0x30 ... 0x39 ~= byte) && !(0x41 ... 0x5A ~= byte) && !(0x61 ... 0x7A ~= byte)
        }
        let first = cells[index]
        guard sign(first) else { return nil }
        var (text, last) = (first.text, first)
        for next in cells[(index + 1)...].prefix(Self.longest - 1) {
            guard sign(next), next.column == last.column + 1, next.foreground == first.foreground, next.bold == first.bold,
                  next.italic == first.italic, next.faint == first.faint, next.inverse == first.inverse, next.selected == first.selected,
                  next.background == first.background else { break }
            text += next.text
            last = next
        }
        // Only what the font does join: every other pair of signs would be one more picture in the atlas, and a host
        // can print any.
        guard text.count > 1, atlas.joins(text, bold: first.bold, italic: first.italic) else { return nil }
        joining = true
        if let cursor = frame.cursor, cursor.row == row, first.column ... last.column ~= cursor.column { return nil }
        return text
    }

    /// The longest run drawn as one: the font's longest ligatures, and a line of dashes is not one picture a length.
    private static let longest = 6

    /// The rectangle of a cell's text, or nil for text with nothing to see (or no room left in the atlas).
    private func glyph(_ text: String, bold: Bool, italic: Bool, wide: Bool, column: Int, top: Float, color: SIMD4<Float>) -> Instance? {
        var at = SIMD2(Float(column) * Float(cell.width), top)
        let slot: GlyphAtlas.Slot?
        // Three bytes, the first scalar's: one of those the atlas draws itself, alone in its cell.
        if text.utf8.count == 3, let first = text.unicodeScalars.first, BoxDrawing.draws(first.value) {
            slot = atlas.slot(for: .box(first.value, height: Int(cell.height))) // the whole cell, from its corner
        } else {
            slot = atlas.slot(for: text, bold: bold, italic: italic, wide: wide)
            if let slot { at += SIMD2(slot.origin.x, baseline + slot.origin.y) }
        }
        guard let slot, slot.size.x > 0 else { return nil }
        return Instance(rect: SIMD4(at.x, at.y, slot.size.x, slot.size.y), uv: slot.uv,
                        color: slot.colour ? SIMD4(repeating: color.w) : color, kind: SIMD4(slot.colour ? 2 : 1, Float(column), wide ? 2 : 1, 0))
    }

    private func buildTail(_ frame: VTFrame) {
        tail.removeAll(keepingCapacity: true)
        blinking = 0
        let (wide, high) = (Float(cell.width), Float(cell.height))
        swell.z = 1
        if let shine {
            // A band a few cells wide, from before the selection's left edge to past its right one, a line later the
            // lower it is: it leans, as a glint does. Over the text, which it lights with its ground.
            let chosen = rows.indices.compactMap { y in rows[y].chosen.map { (y, $0) } }
            if let top = chosen.first?.0, let bottom = chosen.last?.0,
               let left = chosen.map({ $0.1.lowerBound }).min(), let right = chosen.map({ $0.1.upperBound }).max() {
                let (half, lean) = (max(3, Float(right - left + 1) * 0.12) * wide, high * 0.5)
                let (from, to) = (Float(left) * wide - half * 1.5, Float(right + 1) * wide + half * 1.5 + Float(bottom - top) * lean)
                let eased = shine * shine * (3 - 2 * shine)
                // Light on a selection it can be seen on, a faint shade on one that is near white already.
                let ground = selection?.background ?? frame.foreground
                let bright = (0.2126 * Float(ground.red) + 0.7152 * Float(ground.green) + 0.0722 * Float(ground.blue)) / 255 > 0.7
                // It comes up over the first fifth of its way and goes over the last, and is fainter the more lines it
                // has to cross (from ten to seventy of them): a screen of light all at once is a flash.
                func rise(_ value: Float) -> Float { let t = min(max(value, 0), 1); return t * t * (3 - 2 * t) }
                let strength = rise(shine / 0.2) * (1 - rise((shine - 0.8) / 0.2)) * (1 - 0.5 * rise(Float(bottom - top - 10) / 60))
                let light = (bright ? SIMD4<Float>(0, 0, 0, 0.16) : SIMD4<Float>(repeating: 0.4)) * strength
                // One line for every row of it: the shader leans it by half a pixel for each pixel down.
                let centre = from + (to - from) * eased + Float(top) * lean
                // And what is selected swells and settles with it, about its middle: by a fiftieth, or less where
                // that would move its edges more than a few pixels.
                let (across, down) = (Float(right + 1 - left) * wide / 2, Float(bottom + 1 - top) * high / 2)
                swell = SIMD3(Float(left) * wide + across, Float(top) * high + down, 1 + min(0.02, 5 / max(across, down)) * sin(.pi * shine))
                for (y, columns) in chosen {
                    tail.append(Instance(rect: SIMD4(Float(columns.lowerBound) * wide, Float(y) * high, Float(columns.count) * wide, high),
                                         uv: SIMD4(centre, half, centre, half), color: light, kind: SIMD4(3, 0, 0, 0)))
                }
            }
        }
        let before = tail.count
        if !preedit.isEmpty, let caret = frame.caret {
            // On the terminal's background, as what it stands over is not part of it; kept on the line when the
            // cursor is near its end.
            let widths = preedit.map { max(1, VTFrame.width(of: $0)) }
            let total = widths.reduce(0, +)
            var column = max(0, min(caret.column, frame.columns - total))
            let (x, y, ink) = (Float(column) * wide, Float(caret.row) * high, frame.foreground.premultiplied(1))
            tail.append(Instance(rect: SIMD4(x, y, Float(total) * wide, high), color: frame.background.premultiplied(1)))
            for (character, width) in zip(preedit, widths) {
                if let glyph = glyph(String(character), bold: false, italic: false, wide: width == 2, column: column, top: y, color: ink) {
                    tail.append(glyph)
                }
                column += width
            }
            let under = min(y + baseline + Float(atlas.underline), y + high - stroke)
            return tail.append(Instance(rect: SIMD4(x, under, Float(total) * wide, stroke), color: ink))
        }
        guard let cursor = frame.cursor, cursor.row < rows.count else { return }
        let (x, y) = (Float(cursor.column) * wide, Float(cursor.row) * high)
        let color = (frame.cursorColor ?? frame.foreground).premultiplied(1)
        switch cursorHollow && cursor.style == .block ? .hollow : cursor.style {
        case .block:
            // Over the whole of what it is on, a wide character from either of its cells, with the glyph drawn
            // again over the block in the background's colour: emoji in their own.
            let under = rows[cursor.row].marks.first {
                $0.kind.z > 0 && Int($0.kind.y) <= cursor.column && cursor.column < Int($0.kind.y + $0.kind.z)
            }
            tail.append(Instance(rect: SIMD4(under.map { $0.kind.y * wide } ?? x, y, (under?.kind.z ?? 1) * wide, high), color: color))
            if var under {
                if under.kind.x == 1 { under.color = frame.background.premultiplied(1) }
                tail.append(under)
            }
        case .bar: tail.append(Instance(rect: SIMD4(x, y, stroke, high), color: color))
        case .underline: tail.append(Instance(rect: SIMD4(x, y + high - stroke, wide, stroke), color: color))
        case .hollow:
            for rect in [SIMD4(x, y, wide, stroke), SIMD4(x, y + high - stroke, wide, stroke),
                         SIMD4(x, y, stroke, high), SIMD4(x + wide - stroke, y, stroke, high)] {
                tail.append(Instance(rect: rect, color: color))
            }
        }
        blinking = tail.count - before
    }

    /// Draws what was prepared into `texture`, over `clear` (clear by default: what is behind shows through), and
    /// shows `drawable` when it is done.
    public func draw(to texture: MTLTexture, clear: MTLClearColor = MTLClearColor(), presenting drawable: MTLDrawable? = nil, wait: Bool = false) {
        draw([(texture, 0)], clear: clear, presenting: drawable.map { [$0] } ?? [], wait: wait)
    }

    /// Draws what was prepared into bands of the picture, each texture the part of it from `top` pixels down, and
    /// shows the drawables together when they are done. Every rectangle is drawn into every band and cut at its
    /// edges, so a glyph that hangs over one is whole.
    public func draw(_ bands: [(texture: MTLTexture, top: Int)], clear: MTLClearColor = MTLClearColor(), presenting drawables: [MTLDrawable] = [],
                     wait: Bool = false) {
        guard let commands = shared.queue.makeCommandBuffer() else { return }
        let shown = text - (cursorVisible ? 0 : blinking)
        for (texture, top) in bands {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = clear
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            if shown > 0 || !images.isEmpty, let buffer = buffers[turn] {
                var viewport = [SIMD4(Float(texture.width), Float(texture.height), swell.x, swell.y), SIMD4(swell.z, Float(top), 0, 0)]
                encoder.setRenderPipelineState(shared.pipeline)
                encoder.setVertexBuffer(buffer, offset: 0, index: 0)
                encoder.setVertexBytes(&viewport, length: MemoryLayout<SIMD4<Float>>.stride * 2, index: 1)
                encoder.setFragmentTexture(atlas.texture, index: 0)
                encoder.setFragmentTexture(atlas.colourTexture, index: 1)
                encoder.setFragmentTexture(atlas.texture, index: 2) // a picture's place, never read for text
                // From the bottom up, as the library orders it: images under the backgrounds, the backgrounds, images
                // between them and the text, the text, images over it.
                func rectangles(_ range: Range<Int>) {
                    guard !range.isEmpty else { return }
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count, baseInstance: range.lowerBound)
                }
                func pictures(_ layer: VTImage.Layer) {
                    for (index, image) in images.enumerated() where image.layer == layer {
                        guard let picture = textures[image.id]?.texture else { continue }
                        encoder.setFragmentTexture(picture, index: 2)
                        rectangles(text + index ..< text + index + 1)
                    }
                }
                pictures(.belowBackground)
                rectangles(0 ..< min(backs, shown))
                pictures(.belowText)
                rectangles(min(backs, shown) ..< shown)
                pictures(.aboveText)
            }
            encoder.endEncoding()
        }
        for drawable in drawables { commands.present(drawable) }
        commands.commit()
        if wait { commands.waitUntilCompleted() }
    }

    /// What was prepared, as a picture of `width` by `height` pixels: for a test or a capture to look at. With
    /// `band`, drawn as a view draws it, in bands that many pixels high, and put together.
    public func image(width: Int, height: Int, over clear: MTLClearColor = MTLClearColor(), band: Int? = nil) -> CGImage? {
        let band = band ?? height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for top in stride(from: 0, to: height, by: band) {
            let high = min(band, height - top)
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: high, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
            draw([(texture, top)], clear: clear, wait: true)
            pixels.withUnsafeMutableBytes {
                texture.getBytes($0.baseAddress! + top * width * 4, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, high), mipmapLevel: 0)
            }
        }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGDataProvider(data: Data(pixels) as CFData).flatMap {
            CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info), provider: $0,
                    decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }
}

private extension VTColor {
    func premultiplied(_ alpha: Float) -> SIMD4<Float> {
        SIMD4(Float(red) / 255 * alpha, Float(green) / 255 * alpha, Float(blue) / 255 * alpha, alpha)
    }
}
