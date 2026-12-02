// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CoreText
import Metal
import SoltzVT

/// Every grapheme the terminals of one font have shown, in each style they showed it in, drawn once by Core Text
/// into a slot of a texture and looked up from then on. Core Text finds a font for what the terminal's own lacks.
/// A slot is as large as the glyph's ink, so one that leans or hangs out of its cell is whole. There are two
/// textures: one channel for what takes its colour from the text, and four, made when first needed, for what has
/// colours of its own (emoji). Every renderer of the font shares it (`RenderResources`), which is why it and they
/// are the main thread's.
@MainActor
final class GlyphAtlas {
    enum Key: Hashable {
        case text(String, bold: Bool, italic: Bool, wide: Bool)
        /// Characters of as many cells drawn as one line of text, so the font joins those it has a ligature for.
        case run(String, bold: Bool, italic: Bool)
        /// A box-drawing or block character over a whole cell that high (`BoxDrawing`).
        case box(UInt32, height: Int)
        /// One cell's length of an underline.
        case underline(VTCell.Underline)
    }

    struct Slot {
        /// Where it is in its texture, in texels: left, top, right, bottom. All zero for what has no ink.
        var uv = SIMD4<Float>(repeating: 0)
        /// Its top left corner from the cell's left edge and the baseline, in pixels, down being more.
        var origin = SIMD2<Float>(repeating: 0)
        /// In the texture of four channels.
        var colour = false
        var size: SIMD2<Float> { SIMD2(uv.z - uv.x, uv.w - uv.y) }
    }

    /// A texture filled in shelves: left to right, and a new shelf under the tallest of the last.
    private struct Page {
        let texture: MTLTexture
        var x = 0, y = 0, shelf = 0

        init?(device: MTLDevice, format: MTLPixelFormat, side: Int) {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: side, height: side, mipmapped: false)
            descriptor.usage = .shaderRead
            guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
            self.texture = texture
        }

        /// Room for that many pixels, or nil when there is none left.
        mutating func place(_ width: Int, _ height: Int) -> (x: Int, y: Int)? {
            if x + width > texture.width { (x, y, shelf) = (0, y + shelf, 0) }
            guard width <= texture.width, y + height <= texture.height else { return nil }
            defer { (x, shelf) = (x + width, max(shelf, height)) }
            return (x, y)
        }
    }

    /// A cell at the font's own line height, in pixels, and its baseline from the cell's top.
    let cell: CGSize
    let ascent: CGFloat
    /// How thick a line is (underlines, a light box line), where an underline's top is under the baseline, and
    /// where a line through the text has its top above it.
    let stroke: Int
    let underline, strike: CGFloat
    /// Goes up each time the atlas starts over: slots handed out before are another glyph's now.
    private(set) var generation = 0
    /// A glyph found no room. Whoever was drawing starts the atlas over (`reset`) and puts its lines together again.
    private(set) var isFull = false

    private let device: MTLDevice
    private let side: Int
    private let fonts: [CTFont] // plain, bold, italic, bold italic
    private let shapes: CTFont
    private let measure: CGContext?
    private var grey: Page
    private var coloured: Page?
    private var slots: [Key: Slot] = [:]
    /// The slots of single bytes by byte and style: most of what a terminal shows, found without hashing its text.
    private var letters = [Slot?](repeating: nil, count: 512)

    var texture: MTLTexture { grey.texture }
    /// The one with colours of its own, or the other in its place until an emoji has been shown: none is sampled
    /// of it then, and a shader's texture may not be missing.
    var colourTexture: MTLTexture { coloured?.texture ?? grey.texture }

    /// `size` is the font's in pixels. `side` is the textures' width and height.
    /// The font of a terminal no font is named for: JetBrains Mono, as the shipped engine has built in, from the
    /// files beside this code and for this process only. Nil without them, when the system's own stands in.
    private static let registered: Bool = {
        let files = Bundle.module.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? []
        return !files.isEmpty && files.allSatisfy { CTFontManagerRegisterFontsForURL($0 as CFURL, .process, nil) }
    }()

    private static func builtIn(_ size: CGFloat) -> CTFont? {
        registered ? CTFontCreateWithName("JetBrainsMonoNF-Regular" as CFString, size, nil) : nil
    }

    /// The font a setting names, else the built-in one; nil when the system's own stands in.
    static func own(_ fontName: String?, _ size: CGFloat) -> CTFont? {
        let named = fontName.flatMap { name -> CTFont? in
            if let font = NSFont(name: name, size: size) { return font as CTFont }
            let family = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: name] as CFDictionary)
            let font = CTFontCreateWithFontDescriptor(family, size, nil)
            return (CTFontCopyFamilyName(font) as String).caseInsensitiveCompare(name) == .orderedSame ? font : nil
        }
        return named ?? builtIn(size)
    }

    init?(device: MTLDevice, fontName: String?, size: CGFloat, side: Int = 2048) {
        // A font by its own name, or the first of a family by the family's, as a setting names it. Core Text
        // answers a name it does not know with a font of its choosing: that is told by the family it comes back with.
        let own = Self.own(fontName, size)
        let plain = own ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) as CTFont
        func with(_ traits: CTFontSymbolicTraits, _ font: CTFont) -> CTFont {
            CTFontCreateCopyWithSymbolicTraits(font, size, nil, traits, traits) ?? font
        }
        let bold = own == nil ? NSFont.monospacedSystemFont(ofSize: size, weight: .bold) as CTFont : with(.traitBold, plain)
        fonts = [plain, bold, with(.traitItalic, plain), with(.traitItalic, bold)]
        // Geometric shapes are Menlo's, as in the shipped engine (`font-codepoint-map`): the font's own lacks some,
        // and what stands in for those is as wide as it likes.
        shapes = CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)

        var glyph = CGGlyph(0)
        var letter: UniChar = 0x4D // M
        CTFontGetGlyphsForCharacters(plain, &letter, &glyph, 1)
        let advance = CTFontGetAdvancesForGlyphs(plain, .horizontal, &glyph, nil, 1)
        let (ascent, descent) = (CTFontGetAscent(plain), CTFontGetDescent(plain))
        // Rounded as Ghostty rounds them, so a font at a size has the grid it had there: to the nearest pixel, with
        // the font's leading half over the line and half under it.
        let leading = CTFontGetLeading(plain)
        cell = CGSize(width: advance.rounded(), height: (ascent + descent + leading).rounded())
        self.ascent = cell.height - (leading / 2 + descent).rounded()
        stroke = max(1, Int(ceil(CTFontGetUnderlineThickness(plain))))
        underline = max(1, (-CTFontGetUnderlinePosition(plain)).rounded())
        strike = (CTFontGetXHeight(plain) / 2 + CGFloat(stroke) / 2).rounded()

        guard cell.width >= 1, cell.height >= 1, let grey = Page(device: device, format: .r8Unorm, side: side) else { return nil }
        (self.device, self.side, self.grey) = (device, side, grey)
        measure = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)
    }

    /// Forgets every slot and fills the textures from the start again. Whoever holds slots of before finds out by
    /// `generation`.
    func reset() {
        slots.removeAll(keepingCapacity: true)
        letters = Array(repeating: nil, count: letters.count)
        (grey.x, grey.y, grey.shelf) = (0, 0, 0)
        if coloured != nil { (coloured!.x, coloured!.y, coloured!.shelf) = (0, 0, 0) }
        (generation, isFull) = (generation + 1, false)
    }

    /// Whether the font draws these signs otherwise side by side than each alone: a ligature. Remembered, up to a
    /// number a host cannot print past.
    func joins(_ text: String, bold: Bool, italic: Bool) -> Bool {
        let key = Key.run(text, bold: bold, italic: italic)
        if let known = ligatures[key] { return known }
        if ligatures.count >= 4096 { ligatures.removeAll(keepingCapacity: true) }
        let font = fonts[(bold ? 1 : 0) + (italic ? 2 : 0)]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        var shaped: [CGGlyph] = []
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            shaped += glyphs
        }
        let units = Array(text.utf16)
        var alone = [CGGlyph](repeating: 0, count: units.count)
        CTFontGetGlyphsForCharacters(font, units, &alone, units.count)
        ligatures[key] = shaped != alone
        return shaped != alone
    }
    private var ligatures: [Key: Bool] = [:]

    /// A cell's text: `slot(for:)` of it as `.text`.
    func slot(for text: String, bold: Bool, italic: Bool, wide: Bool) -> Slot? {
        guard text.utf8.count == 1, let byte = text.utf8.first else { return slot(for: .text(text, bold: bold, italic: italic, wide: wide)) }
        let at = Int(byte) | (bold ? 128 : 0) | (italic ? 256 : 0)
        if letters[at] == nil { letters[at] = slot(for: .text(text, bold: bold, italic: italic, wide: wide)) }
        return letters[at]
    }

    /// Where it is in the atlas, drawn first if it is new. Nil when there is no room for it: `isFull` says so then.
    func slot(for key: Key) -> Slot? {
        if let slot = slots[key] { return slot }
        // Remembered past any screen's need, it is full as well: graphemes with nothing to see take no room in the
        // textures, and a host could print new ones for ever.
        if slots.count >= 65536 { isFull = true }
        guard !isFull else { return nil }
        guard let drawn = draw(key) else {
            slots[key] = Slot() // nothing of it to see: remembered, so it is not drawn for nothing again
            return Slot()
        }
        if drawn.colour, coloured == nil {
            // Half the side: emoji are few beside text, and four channels cost four times the memory.
            coloured = Page(device: device, format: .bgra8Unorm, side: side / 2)
        }
        guard let at = drawn.colour ? coloured?.place(drawn.width, drawn.height) : grey.place(drawn.width, drawn.height) else {
            isFull = true
            return nil
        }
        let bytes = drawn.colour ? 4 : 1
        (drawn.colour ? colourTexture : texture).replace(region: MTLRegionMake2D(at.x, at.y, drawn.width, drawn.height), mipmapLevel: 0,
                                                         withBytes: drawn.pixels, bytesPerRow: drawn.width * bytes)
        let slot = Slot(uv: SIMD4(Float(at.x), Float(at.y), Float(at.x + drawn.width), Float(at.y + drawn.height)),
                        origin: drawn.origin, colour: drawn.colour)
        slots[key] = slot
        return slot
    }

    private struct Drawn {
        var pixels: [UInt8]
        var width, height: Int
        var origin: SIMD2<Float>
        var colour = false
    }

    /// A bitmap for `draw` to fill: white on black in one channel, or colours on clear in four.
    private func bitmap(_ width: Int, _ height: Int, colour: Bool = false, flipped: Bool = false, _ draw: (CGContext) -> Void) -> [UInt8]? {
        let bytes = colour ? 4 : 1
        var pixels = [UInt8](repeating: 0, count: width * height * bytes)
        let made = pixels.withUnsafeMutableBytes { buffer -> Bool in
            let info = colour ? CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue : CGImageAlphaInfo.none.rawValue
            let space = colour ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray()
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * bytes,
                                          space: space, bitmapInfo: info) else { return false }
            if flipped { // the first row at the top, for what is laid out in pixels from there
                context.translateBy(x: 0, y: CGFloat(height))
                context.scaleBy(x: 1, y: -1)
            }
            draw(context)
            return true
        }
        return made ? pixels : nil
    }

    private func draw(_ key: Key) -> Drawn? {
        let wide = Int(cell.width)
        switch key {
        case let .box(scalar, height):
            guard height > 0 else { return nil }
            return bitmap(wide, height, flipped: true) { BoxDrawing.draw(scalar, in: $0, width: wide, height: height, stroke: stroke) }
                .map { Drawn(pixels: $0, width: wide, height: height, origin: .zero) }

        case let .underline(kind):
            // A double and a curly one are three strokes high, about where the single one is.
            let high = kind == .double || kind == .curly ? stroke * 3 : stroke
            let top = Float(underline) - (high > stroke ? Float(stroke) : 0)
            return bitmap(wide, high, flipped: true) { context in
                context.setFillColor(gray: 1, alpha: 1)
                func fill(_ x: Int, _ y: Int, _ long: Int) { context.fill(CGRect(x: x, y: y, width: long, height: stroke)) }
                switch kind {
                case .double: fill(0, 0, wide); fill(0, stroke * 2, wide)
                case .dashed: fill(0, 0, wide / 2)
                case .dotted: // as many dots as go in the cell whole, so the next cell goes on in step
                    let dots = max(1, wide / (stroke * 2))
                    for dot in 0 ..< dots { fill(dot * wide / dots, 0, max(1, wide / dots / 2)) }
                case .curly: // one wave a cell, from a pixel before it to a pixel after, so it has no ends
                    let (middle, swing) = (CGFloat(high) / 2, CGFloat(stroke))
                    context.setStrokeColor(gray: 1, alpha: 1)
                    context.setLineWidth(CGFloat(stroke))
                    func wave(_ x: Int) -> CGPoint { CGPoint(x: CGFloat(x), y: middle - swing * sin(2 * .pi * CGFloat(x) / cell.width)) }
                    context.move(to: wave(-1))
                    for x in 0 ... wide + 1 { context.addLine(to: wave(x)) }
                    context.strokePath()
                default: fill(0, 0, wide)
                }
            }.map { Drawn(pixels: $0, width: wide, height: high, origin: SIMD2(0, top)) }

        case let .run(text, bold, italic): return draw(text, bold: bold, italic: italic, cells: text.count, squeezed: true)
        case let .text(text, bold, italic, double): return draw(text, bold: bold, italic: italic, cells: double ? 2 : 1, squeezed: false)
        }
    }

    /// Text over `cells` cells. `squeezed`, it is fitted to them in width alone, by the part of a pixel a cell is
    /// narrower than the font's own advance: each character of a run stays over its cell.
    private func draw(_ text: String, bold: Bool, italic: Bool, cells: Int, squeezed: Bool) -> Drawn? {
        let first = text.unicodeScalars.first?.value ?? 0
        let font = 0x25A0 ... 0x25FF ~= first ? shapes : fonts[(bold ? 1 : 0) + (italic ? 2 : 0)]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white]))
        // What is too wide for its cells is drawn smaller, and what is narrower stands in their middle, as in
        // the shipped engine. The font's own letters are neither: the part of a pixel their advance was rounded
        // by is not too wide.
        let span = cell.width * CGFloat(cells)
        let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
        let fit = advance > span + 1 ? span / advance : 1
        let across = squeezed ? span / advance : fit
        let shift = squeezed ? 0 : ((span - advance * fit) / 2).rounded()
        // A pixel around the ink, for the edge its smoothing has.
        let ink = CTLineGetImageBounds(line, measure).applying(CGAffineTransform(scaleX: across, y: fit)).insetBy(dx: -1, dy: -1).integral
        guard !ink.isNull, ink.width > 2, ink.height > 2 else { return nil }
        let colour = (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).contains { run in
            let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            return CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)
        }
        return bitmap(Int(ink.width), Int(ink.height), colour: colour) { context in
            context.translateBy(x: -ink.minX, y: -ink.minY)
            context.scaleBy(x: across, y: fit)
            context.textPosition = .zero
            context.setShouldSmoothFonts(false) // as Ghostty draws without `font-thicken`: smoothed, strokes are heavier
            CTLineDraw(line, context)
        }.map {
            Drawn(pixels: $0, width: Int(ink.width), height: Int(ink.height), origin: SIMD2(Float(shift + ink.minX), Float(-ink.maxY)), colour: colour)
        }
    }
}

/// The terminal's font for what is to read as the terminal does and is not one: the code editor's text.
public enum TerminalFonts {
    /// The font a terminal of this name and size draws its plain text in: the named one, else the built-in one, else
    /// the system's.
    @MainActor public static func plain(named fontName: String?, size: CGFloat) -> NSFont {
        (GlyphAtlas.own(fontName, size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) as CTFont) as NSFont
    }
}
