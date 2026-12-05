// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CoreText
import Metal

/// Textures glyphs are packed into, in pages of `side` texels square made as they are needed, up to `pages`; each
/// filled in shelves: rows as tall as the tallest glyph put in them, each filled from the left. Where a bitmap is says
/// its page too: its `y` is the page's number of sides down, then its place in the page, so a uv made from it, as text
/// makes one, finds the page in the shader. With every page made and full, the one drawn from longest ago is emptied
/// for what comes, its bitmaps forgotten (`onEvict`): a file of thousands of characters (CJK, emoji) scrolls through
/// them without emptying all of them. Only a page drawn from in the last tenth of a second is kept, as a frame in
/// flight may still read it; with none to empty, it is full until `reset`.
@MainActor
final class Atlas {
    private(set) var pages: [MTLTexture] = []
    let side: Int, most: Int
    private let device: MTLDevice, format: MTLPixelFormat
    private var shelfY = 0, shelfHeight = 0, x = 0, current = 0
    /// When each page was last drawn from.
    private var lastUsed: [CFTimeInterval] = []
    private(set) var isFull = false
    /// A page was emptied for reuse: what was on it is to be forgotten.
    var onEvict: (Int) -> Void = { _ in }
    /// The time, which tests set.
    var now: () -> CFTimeInterval = CACurrentMediaTime

    init?(device: MTLDevice, format: MTLPixelFormat, side: Int, pages: Int) {
        (self.device, self.format, self.side, most) = (device, format, side, max(pages, 1))
        guard let first = makePage() else { return nil }
        self.pages = [first]
        lastUsed = [0]
    }

    private func makePage() -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: side, height: side, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        return device.makeTexture(descriptor: descriptor)
    }

    /// Page `index`'s texture; the first where there is no such page, so the shader always has one bound.
    func texture(_ index: Int) -> MTLTexture { pages.indices.contains(index) ? pages[index] : pages[0] }

    /// A bitmap at `y` (as `place` gave it) is drawn from now.
    func touch(y: Int) { lastUsed[y / side] = now() }

    /// Where a bitmap of `width` by `height` goes, its rows copied from `bytes`: `y` counts the pages above its own. Nil
    /// once every page is full and none can be emptied.
    func place(width: Int, height: Int, bytes: UnsafeRawPointer, bytesPerRow: Int) -> (x: Int, y: Int)? {
        guard !isFull, width <= side, height <= side else { return nil }
        if x + width > side {
            (shelfY, x, shelfHeight) = (shelfY + shelfHeight + 1, 0, 0) // a texel between shelves: nearest never bleeds
        }
        if shelfY + height > side, !nextPage() {
            isFull = true
            return nil
        }
        let at = (x: x, y: shelfY)
        pages[current].replace(region: MTLRegionMake2D(at.x, at.y, width, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: bytesPerRow)
        x += width + 1
        shelfHeight = max(shelfHeight, height)
        lastUsed[current] = now()
        return (at.x, current * side + at.y)
    }

    /// The next page to fill: a new one, else the one drawn from longest ago, emptied, unless a frame may still read it.
    private func nextPage() -> Bool {
        if pages.count < most, let page = makePage() {
            pages.append(page)
            lastUsed.append(now())
            current = pages.count - 1
        } else {
            let old = now() - 0.1
            guard let victim = pages.indices.filter({ $0 != current && lastUsed[$0] < old }).min(by: { lastUsed[$0] < lastUsed[$1] }) else {
                return false
            }
            onEvict(victim)
            current = victim
        }
        (shelfY, shelfHeight, x) = (0, 0, 0)
        return true
    }

    /// Every page empty: filled again from the first. The pages made are kept.
    func reset() {
        (shelfY, shelfHeight, x, current, isFull) = (0, 0, 0, 0, false)
    }
}

/// Glyphs rasterised once each, per font, size, scale, quarter of a pixel across and smoothing, into the mask atlas
/// (coverage, drawn in a text's colour) or, for a font whose glyphs have colours of their own (emoji), the colour atlas.
/// Smoothed (its stems darkened) as AppKit draws a label, or not, as the terminal and the editor draw code.
@MainActor
public final class GlyphCache {
    let mask: Atlas
    let colored: Atlas

    /// A glyph as drawn: where its bitmap is in its atlas, and where its top left is from the pen, in pixels.
    struct Entry {
        let colored: Bool
        let x: Int, y: Int, width: Int, height: Int
        let left: Int, top: Int
        var isEmpty: Bool { width == 0 || height == 0 }
    }

    private struct Key: Hashable {
        /// The font and its size, as `fontID` numbers them.
        let font: Int
        let glyph: CGGlyph
        let phase: Int
        let scale: CGFloat
        let smoothed: Bool
        let darkText: Bool
    }

    private var entries: [Key: Entry] = [:]
    /// How many glyphs are rasterised.
    var count: Int { entries.count }
    /// An atlas filled in this frame: it is emptied before the next, which draws everything again.
    public private(set) var overflowed = false

    /// Pages of each atlas at most (the shader binds as many): 4 MB a mask page, 16 MB a colour page, made only once
    /// the ones before them are full.
    static let maskPages = 4, colorPages = 2

    init?(device: MTLDevice, side: Int = 2048) {
        guard let mask = Atlas(device: device, format: .r8Unorm, side: side, pages: Self.maskPages),
              let colored = Atlas(device: device, format: .bgra8Unorm, side: side, pages: Self.colorPages) else { return nil }
        (self.mask, self.colored, self.device) = (mask, colored, device)
        mask.onEvict = { [unowned self] page in forget(page, colored: false) }
        colored.onEvict = { [unowned self] page in forget(page, colored: true) }
    }

    /// What was on page `page` of an atlas, forgotten: it is emptied for other glyphs.
    private func forget(_ page: Int, colored: Bool) {
        func on(_ entry: Entry) -> Bool { entry.colored == colored && !entry.isEmpty && entry.y / mask.side == page }
        entries = entries.filter { !on($0.value) }
        symbols = symbols.filter { !on($0.value) }
        images = images.filter { !on($0.value) }
    }

    /// `entry` is drawn from in this frame: its page is not the next emptied.
    private func touch(_ entry: Entry) -> Entry {
        if !entry.isEmpty { (entry.colored ? colored : mask).touch(y: entry.y) }
        return entry
    }

    /// Each font as a number, by its object (kept, so no other font is made at its address while it is here), else by
    /// its PostScript name and size: a glyph's key is then not a string made for every glyph of every frame.
    private var fontObjects: [ObjectIdentifier: (font: CTFont, id: Int)] = [:]
    private var fontNames: [String: Int] = [:]

    private func fontID(_ font: CTFont) -> Int {
        if let have = fontObjects[ObjectIdentifier(font)] { return have.id }
        let name = "\(CTFontCopyPostScriptName(font))\u{0}\(CTFontGetSize(font))"
        let id = fontNames[name] ?? fontNames.count
        fontNames[name] = id
        if fontObjects.count > 512 { fontObjects.removeAll(keepingCapacity: true) }
        fontObjects[ObjectIdentifier(font)] = (font, id)
        return id
    }

    // MARK: Pictures of their own: a texture each, at the picture's own size

    private let device: MTLDevice
    private var pictures: [String: (texture: MTLTexture, used: CFTimeInterval)] = [:]
    /// How long a picture not drawn is kept, and how many bytes of them at most (the least lately drawn go first).
    static let pictureKept: CFTimeInterval = 30, pictureBytes = 256 << 20

    /// The texture of the picture `key`, made by `make` the first time at the image's own pixel size (a Markdown
    /// picture 1200 pixels wide): the GPU scales it into whatever rectangle it is drawn in, so a new width makes none
    /// anew, and the atlases' pages are left to glyphs. Nil when `make` has none.
    func picture(_ key: String, make: () -> CGImage?) -> MTLTexture? {
        let now = CACurrentMediaTime()
        if let have = pictures[key] {
            pictures[key]?.used = now
            return have.texture
        }
        guard let image = make(), image.width > 0, image.height > 0, image.width <= 16384, image.height <= 16384 else { return nil }
        let (width, height) = (image.width, image.height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.displayP3)!, // as the canvas draws
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: width * 4)
        pictures[key] = (texture, now)
        forgetPictures(now: now)
        return texture
    }

    /// Pictures not drawn for `pictureKept`, and the least lately drawn past `pictureBytes`, let go of.
    private func forgetPictures(now: CFTimeInterval) {
        pictures = pictures.filter { now - $0.value.used < Self.pictureKept }
        var bytes = pictures.values.reduce(0) { $0 + $1.texture.width * $1.texture.height * 4 }
        for (key, value) in pictures.sorted(by: { $0.value.used < $1.value.used }) where bytes > Self.pictureBytes {
            pictures[key] = nil
            bytes -= value.texture.width * value.texture.height * 4
        }
    }

    /// How many pictures are kept: what tests read.
    var picturesKept: Int { pictures.count }

    /// Before a frame: an atlas that filled in the frame before, with no page to empty, is emptied whole, and its
    /// glyphs are drawn again as they are asked for.
    public func beginFrame() {
        if !pictures.isEmpty { forgetPictures(now: CACurrentMediaTime()) }
        guard overflowed || mask.isFull || colored.isFull else { return }
        entries.removeAll(keepingCapacity: true)
        symbols.removeAll(keepingCapacity: true)
        images.removeAll(keepingCapacity: true)
        mask.reset()
        colored.reset()
        overflowed = false
    }

    /// The quarter of a pixel `x` (in pixels) falls in, and the pixel: a glyph is drawn at one of four places across
    /// a pixel, so text keeps its spacing without a bitmap for every position.
    nonisolated static func phase(of x: CGFloat) -> (pixel: Int, phase: Int) {
        let quarters = Int((x * 4).rounded(.toNearestOrAwayFromZero))
        let pixel = Int((Double(quarters) / 4).rounded(.down))
        return (pixel, quarters - pixel * 4)
    }

    /// `darkText`: the glyph is drawn dark on a light ground, whose smoothing darkens its stems less than light text's.
    func entry(font: CTFont, glyph: CGGlyph, phase: Int, scale: CGFloat, smoothed: Bool, darkText: Bool = false) -> Entry? {
        let darkText = smoothed && darkText // unsmoothed, the coverage is the same either way
        let key = Key(font: fontID(font), glyph: glyph, phase: phase, scale: scale, smoothed: smoothed, darkText: darkText)
        if let have = entries[key] { return touch(have) }
        guard let made = rasterise(font: font, glyph: glyph, phase: phase, scale: scale, smoothed: smoothed, darkText: darkText) else {
            overflowed = true
            return nil
        }
        entries[key] = made
        return made
    }

    private struct SymbolKey: Hashable {
        let name: String
        let size: CGFloat
        let weight: CGFloat
        let scale: CGFloat
        let monochrome: Bool
    }

    private var symbols: [SymbolKey: Entry] = [:]

    /// An SF Symbol as a mask, drawn in a colour as text is: `size` points, of `weight`. `left` and `top` are from the
    /// symbol's middle, so it is placed by where its centre goes. Nil for a name the system does not have.
    func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight, scale: CGFloat, monochrome: Bool = false) -> Entry? {
        let key = SymbolKey(name: name, size: size, weight: weight.rawValue, scale: scale, monochrome: monochrome)
        if let have = symbols[key] { return touch(have) }
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            // In an opaque colour: a template is otherwise drawn in the label's, which is not, and its coverage with it.
            // Hierarchical, as AppKit draws a template: a symbol of several layers keeps its lighter ones lighter (in a
            // palette of one colour every layer was solid, and `laptopcomputer` had twice the old sidebar's ink).
            // Monochrome, every layer whole, as SwiftUI's `Image(systemName:)` draws one unless asked otherwise (pip.enter's
            // back window, hierarchical, had 0.80 of its ink).
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight)
                .applying(monochrome ? .preferringMonochrome() : .init(hierarchicalColor: .black))) else { return nil }
        let width = Int((image.size.width * scale).rounded(.up)) + 2, height = Int((image.size.height * scale).rounded(.up)) + 2
        // Drawn in colour and its coverage taken: AppKit draws nothing into a bitmap of alpha alone.
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        // At its own size in a context scaled, as SwiftUI and AppKit draw it on a screen of that scale: drawn into a box
        // `scale` times its size, a symbol is laid out for that box and stretched to it (an 11 point xmark 19×17 pixels
        // at 2×, SwiftUI's 17×17; every symbol a point too wide and 8 to 11% too heavy).
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 1 / scale, y: 1 / scale, width: image.size.width, height: image.size.height))
        NSGraphicsContext.restoreGraphicsState()
        let coverage = (0..<(width * height)).map { pixels[$0 * 4 + 3] }
        guard let at = coverage.withUnsafeBytes({ mask.place(width: width, height: height, bytes: $0.baseAddress!, bytesPerRow: width) }) else {
            overflowed = true
            return nil
        }
        // Centred by its alignment rectangle, as SwiftUI centres a symbol: narrower than the image where the symbol leans
        // (arrow.clockwise, doc.text.magnifyingglass: half a point), which had them a pixel left of SwiftUI's.
        let lean = Int(((image.size.width / 2 - image.alignmentRect.midX) * scale).rounded())
        let made = Entry(colored: false, x: at.x, y: at.y, width: width, height: height, left: -width / 2 + lean, top: -height / 2)
        symbols[key] = made
        return made
    }

    private struct ImageKey: Hashable {
        let key: String
        let width: CGFloat, height: CGFloat
        let scale: CGFloat
        let mask: Bool
    }

    private var images: [ImageKey: Entry] = [:]

    /// A picture in its own colours, `size` points, drawn once for its `key` (what it is a picture of: a file type's
    /// icon by its type) by `make`, which is asked only the first time. As a `mask`, its coverage alone, to be drawn in
    /// a colour.
    func image(_ key: String, size: CGSize, scale: CGFloat, mask asMask: Bool = false, make: () -> NSImage?) -> Entry? {
        let imageKey = ImageKey(key: key, width: size.width, height: size.height, scale: scale, mask: asMask)
        if let have = images[imageKey] { return touch(have) }
        guard let image = make() else { return nil }
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.displayP3)!, // a picture's colours as the canvas draws
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let data = context.data else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        // The representation for this size and scale, as an image view would choose it.
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let placed: (x: Int, y: Int)?
        if asMask { // its alpha, which is the last byte of each pixel in this order
            let pixels = data.assumingMemoryBound(to: UInt8.self)
            let coverage = (0..<(width * height)).map { pixels[$0 * 4 + 3] }
            placed = coverage.withUnsafeBytes { mask.place(width: width, height: height, bytes: $0.baseAddress!, bytesPerRow: width) }
        } else {
            placed = colored.place(width: width, height: height, bytes: data, bytesPerRow: width * 4)
        }
        guard let at = placed else {
            overflowed = true
            return nil
        }
        let made = Entry(colored: !asMask, x: at.x, y: at.y, width: width, height: height, left: 0, top: 0)
        images[imageKey] = made
        return made
    }

    private func rasterise(font: CTFont, glyph: CGGlyph, phase: Int, scale: CGFloat, smoothed: Bool, darkText: Bool) -> Entry? {
        var glyph = glyph
        let sized = CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) * scale, nil, nil)
        let bounds = CTFontGetBoundingRectsForGlyphs(sized, .default, &glyph, nil, 1)
        let colored = CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)
        guard !bounds.isNull, bounds.width > 0, bounds.height > 0 else {
            return Entry(colored: colored, x: 0, y: 0, width: 0, height: 0, left: 0, top: 0)
        }
        // A pixel of room each side for the edge's softness; the pen where the glyph's origin falls in the bitmap.
        let left = Int(bounds.minX.rounded(.down)) - 1, bottom = Int(bounds.minY.rounded(.down)) - 1
        let width = Int((bounds.maxX + CGFloat(phase) / 4).rounded(.up)) + 1 - left
        let height = Int(bounds.maxY.rounded(.up)) + 1 - bottom
        let bytesPerPixel = colored ? 4 : 1
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * bytesPerPixel,
                                      space: colored ? CGColorSpace(name: CGColorSpace.displayP3)! : CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: colored ? CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                                                          : CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setAllowsFontSmoothing(smoothed)
        context.setShouldSmoothFonts(smoothed)
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)
        context.setAllowsFontSubpixelQuantization(false)
        context.setShouldSubpixelQuantizeFonts(false)
        // Dark text is drawn black on white and its coverage read back inverted: smoothing thickens it as it would
        // there. Light text, white on black.
        if !colored, darkText {
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(gray: 0, alpha: 1)
        } else if !colored {
            context.setFillColor(gray: 1, alpha: 1)
        }
        var position = CGPoint(x: CGFloat(-left) + CGFloat(phase) / 4, y: CGFloat(-bottom))
        CTFontDrawGlyphs(sized, &glyph, &position, 1, context)
        guard let data = context.data else { return nil }
        if !colored, darkText {
            let bytes = data.assumingMemoryBound(to: UInt8.self)
            for index in 0..<(width * height) { bytes[index] = 255 - bytes[index] }
        }
        let atlas = colored ? self.colored : mask
        guard let at = atlas.place(width: width, height: height, bytes: data, bytesPerRow: width * bytesPerPixel) else { return nil }
        // The bitmap's top left from the pen: `left` across, and up from the baseline by its height above it.
        return Entry(colored: colored, x: at.x, y: at.y, width: width, height: height, left: left, top: -(height + bottom))
    }
}
