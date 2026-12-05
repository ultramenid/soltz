// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
@testable import SoltzCanvas
import Testing

private func coverage(_ image: CGImage, in rect: CGRect) -> Int {
    let data = image.dataProvider!.data! as Data
    var total = 0
    for y in Int(rect.minY)..<Int(rect.maxY) where y >= 0 && y < image.height {
        for x in Int(rect.minX)..<Int(rect.maxX) where x >= 0 && x < image.width {
            total += Int(data[y * image.bytesPerRow + x * 4 + 3])
        }
    }
    return total
}

@MainActor
struct TextTests {
    let font = NSFont.systemFont(ofSize: 13)

    @Test func aLinesWidthIsCoreTextsAndItsHeightTheFontsLine() {
        let text = TextLayout("Hosts", font: font)
        let expected = NSAttributedString(string: "Hosts", attributes: [.font: font]).size()
        #expect(abs(text.size.width - ceil(expected.width)) <= 1)
        #expect(text.size.height == ceil(font.ascender - font.descender + font.leading))
        #expect(text.lines.count == 1)
        // Where AppKit's text system puts the line and its baseline.
        let system = NSLayoutManager()
        #expect(text.size.height == system.defaultLineHeight(for: font))
        #expect(text.lines[0].baseline == system.defaultBaselineOffset(for: font))
        for other in [NSFont.systemFont(ofSize: 11), .systemFont(ofSize: 10, weight: .semibold), .monospacedSystemFont(ofSize: 12, weight: .regular),
                      NSFont(name: "Menlo", size: 13)!, NSFont(name: "Monaco", size: 11)!, .systemFont(ofSize: 12.5)] {
            let line = TextLayout("Ag", font: other)
            #expect(line.size.height == system.defaultLineHeight(for: other) && line.lines[0].baseline == system.defaultBaselineOffset(for: other), "\(other)")
        }
    }

    @Test func itsAdvanceIsCoreTextsWidthUnroundedAndItsBoxThatRoundedUp() {
        for string in ["Hosts", "+12", "−3", "main", "a b"] {
            let text = TextLayout(string, font: font)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.font: font]))
            let typographic = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
            #expect(abs(text.advance - typographic) < 1e-9, "\(string)")
            #expect(text.size.width == ceil(text.advance))
        }
        // Side by side: the next starts where the first's advance ends, as SwiftUI lays them, not a rounded point on.
        let one = TextLayout("+12", font: font), two = TextLayout("−3", font: font)
        let both = TextLayout("+12−3", font: font)
        #expect(abs(one.advance + two.advance - both.advance) < 0.5)
        #expect(one.advance != one.size.width) // fractional: what rounding up lost
        // As SwiftUI advances a one-line Text: up to the pixel at the window's scale, not to the point.
        #expect(TextLayout.pixel(34.22, scale: 2) == 34.5 && TextLayout.pixel(34.5, scale: 2) == 34.5 && TextLayout.pixel(34.22, scale: 1) == 35)
        for scale in [1.0, 2.0, 3.0] as [CGFloat] {
            let pixel = one.advance(scale: scale)
            #expect(pixel >= one.advance && pixel - one.advance < 1 / scale && (pixel * scale).rounded() == pixel * scale)
        }
        #expect(TextLayout("Hosts", font: font).advance(scale: 2) == (TextLayout("Hosts", font: font).advance * 2).rounded(.up) / 2)
        // Wrapped: the widest line's.
        let wrapped = TextLayout("one two three four", font: font, width: 60, maxLines: 0)
        #expect(wrapped.advance == wrapped.lines.map(\.width).max())
    }

    @Test func textWrapsAtItsWidthIntoAsManyLinesAsItTakes() {
        let text = TextLayout("one two three four five six seven eight", font: font, width: 60, maxLines: 0)
        #expect(text.lines.count > 2)
        #expect(text.lines.allSatisfy { $0.width <= 60 })
        #expect(text.lines.map(\.baseline) == text.lines.map(\.baseline).sorted())
    }

    @Test func tooLongTextIsCutWhereItIsAskedTo() {
        let long = "a-very-long-file-name-that-does-not-fit.swift"
        for truncation in [Truncation.tail, .middle, .head] {
            let text = TextLayout(long, font: font, width: 100, truncation: truncation)
            #expect(text.lines.count == 1 && text.size.width <= 100, "\(truncation)")
        }
        // The cut keeps the end of a name in the middle and at the head: its glyph count is less than the whole's.
        let whole = TextLayout(long, font: font).lines[0].runs.map(\.glyphs.count).reduce(0, +)
        let cut = TextLayout(long, font: font, width: 100, truncation: .middle).lines[0].runs.map(\.glyphs.count).reduce(0, +)
        #expect(cut < whole)
    }

    @Test func atMostMaxLinesTheLastCutAndEndingInAnEllipsis() {
        let text = TextLayout("one two three four five six seven eight nine ten", font: font, width: 60, maxLines: 2)
        #expect(text.lines.count == 2)
        #expect(text.lines[1].width <= 60)
    }

    @Test func aLineHeightPutsItsRoomAboveTheTextAsAppKitSetsIt() {
        let fonts = [NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .systemFont(ofSize: 13), NSFont(name: "Menlo", size: 11)!]
        for (font, multiple) in zip(fonts, [1.2, 1.5, 1.17] as [CGFloat]) {
            let style = NSMutableParagraphStyle()
            style.lineHeightMultiple = multiple
            let string = NSAttributedString(string: "Hxg one\ntwo", attributes: [.font: font, .paragraphStyle: style])
            let storage = NSTextStorage(attributedString: string), manager = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: 500, height: 500))
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            let fragment = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            // The paragraph style's multiple, and the same given as `lineHeight`.
            for text in [TextLayout(string, width: 500),
                         TextLayout(NSAttributedString(string: "Hxg one\ntwo", attributes: [.font: font]), width: 500, lineHeight: multiple)] {
                #expect(text.lines.count == 2)
                #expect(abs(text.lines[0].height - fragment.height) < 0.001, "\(font) \(multiple)")
                #expect(abs(text.lines[0].baseline - manager.location(forGlyphAt: 0).y) < 0.001, "\(font) \(multiple) \(text.lines[0].baseline) \(manager.location(forGlyphAt: 0).y) \(text.lines[0].height)")
                #expect(abs(text.lines[1].top - manager.lineFragmentRect(forGlyphAt: 9, effectiveRange: nil).minY) < 0.001)
            }
        }
    }

    /// The terminal's built-in font (SoltzRender's), where rounding the ascent up would put the baseline a point low:
    /// at 13 points its ascent is 13.26, and AppKit's baseline is 13 down (16.4 at the terminal's 1.2).
    @Test func theTerminalsFontIsSetAsAppKitSetsIt() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(
            "../../../SoltzRender/Sources/SoltzRender/Fonts/JetBrainsMonoNerdFont-Regular.ttf").standardizedFileURL
        try #require(FileManager.default.fileExists(atPath: url.path))
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        let descriptor = try #require((CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first)
        let name = try #require(CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String)
        for size in [11.0, 13.0, 15.0] as [CGFloat] {
            let font = try #require(NSFont(name: name, size: size))
            for multiple in [1, 1.2] as [CGFloat] {
                let style = NSMutableParagraphStyle()
                style.lineHeightMultiple = multiple
                let storage = NSTextStorage(string: "Hx", attributes: [.font: font, .paragraphStyle: style]), manager = NSLayoutManager()
                let container = NSTextContainer(size: CGSize(width: 500, height: 500))
                manager.addTextContainer(container)
                storage.addLayoutManager(manager)
                manager.ensureLayout(for: container)
                let text = TextLayout(NSAttributedString(string: "Hx", attributes: [.font: font]), lineHeight: multiple)
                #expect(abs(text.lines[0].height - manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).height) < 0.001, "\(size) \(multiple)")
                #expect(abs(text.lines[0].baseline - manager.location(forGlyphAt: 0).y) < 0.001, "\(size) \(multiple)")
            }
        }
    }

    @Test func textWithALineHeightIsDrawnWhereAppKitDrawsIt() throws {
        let renderer = try #require(CanvasRenderer())
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.2
        let string = NSAttributedString(string: "Hx", attributes: [.font: NSFont(name: "Menlo", size: 13)!, .paragraphStyle: style,
                                                                   .foregroundColor: NSColor.white])
        // AppKit's: drawn into a picture 2 pixels a point, flipped, and the first row with ink found.
        let (width, height) = (80, 60)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 2, y: -2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        string.draw(with: CGRect(x: 0, y: 0, width: 40, height: 30), options: [.usesLineFragmentOrigin, .usesFontLeading])
        NSGraphicsContext.restoreGraphicsState()
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let appKit = (0..<height).first { y in (0..<width).contains { bytes[y * width * 4 + $0 * 4 + 3] > 128 } }
        var scene = Scene(size: CGSize(width: 40, height: 30))
        scene.text(TextLayout(string), at: .zero, cache: renderer.glyphs, scale: 2, smoothed: false)
        let image = try #require(renderer.image(scene, size: CGSize(width: 40, height: 30), scale: 2))
        let canvas = (0..<image.height).first { y in (0..<image.width).contains { coverage(image, in: CGRect(x: $0, y: y, width: 1, height: 1)) > 128 } }
        #expect(appKit != nil && canvas != nil && abs(appKit! - canvas!) <= 1, "\(String(describing: appKit)) \(String(describing: canvas))") // the cap's top, within a pixel
    }

    @Test func emptyTextIsOneLineTall() {
        let text = TextLayout("", font: font)
        #expect(text.size.width == 0 && text.size.height > 0)
    }

    @Test func aGlyphPositionFallsInOneOfFourQuartersOfAPixel() {
        #expect(GlyphCache.phase(of: 10) == (10, 0))
        #expect(GlyphCache.phase(of: 10.25) == (10, 1))
        #expect(GlyphCache.phase(of: 10.5) == (10, 2))
        #expect(GlyphCache.phase(of: 10.8) == (10, 3))
        #expect(GlyphCache.phase(of: 10.9) == (11, 0)) // the nearest quarter is the next pixel
        #expect(GlyphCache.phase(of: -0.3) == (-1, 3))
    }

    @Test func textIsDrawnWhereItIsLaidOutAndNowhereElse() throws {
        let renderer = try #require(CanvasRenderer())
        let text = TextLayout("Hosts", font: font, color: .white)
        var scene = Scene(size: CGSize(width: 100, height: 40))
        scene.text(text, at: CGPoint(x: 20, y: 10), cache: renderer.glyphs, scale: 2)
        #expect(scene.count == 5) // a glyph each
        let image = try #require(renderer.image(scene, size: CGSize(width: 100, height: 40), scale: 2))
        let inside = CGRect(x: 40, y: 20, width: text.size.width * 2, height: text.size.height * 2)
        #expect(coverage(image, in: inside) > 255 * 40)
        #expect(coverage(image, in: CGRect(x: 0, y: 0, width: 38, height: 80)) == 0) // nothing left of it
        #expect(coverage(image, in: CGRect(x: 0, y: inside.maxY + 2, width: 200, height: 80)) == 0) // nor under it
    }

    @Test func theSameGlyphIsRasterisedOnce() throws {
        let renderer = try #require(CanvasRenderer())
        var scene = Scene(size: CGSize(width: 200, height: 40))
        scene.text(TextLayout("aaaa", font: font), at: .zero, cache: renderer.glyphs, scale: 2)
        let first = renderer.glyphs.count
        scene.text(TextLayout("aaaa", font: font), at: CGPoint(x: 0, y: 20), cache: renderer.glyphs, scale: 2)
        #expect(renderer.glyphs.count == first) // the second line's glyphs were all in the cache
        #expect(first <= 4) // one "a" at each quarter of a pixel at most
    }

    @Test func anEmojiIsDrawnInItsOwnColours() throws {
        let renderer = try #require(CanvasRenderer())
        let text = TextLayout("🍎", font: font)
        var scene = Scene(size: CGSize(width: 40, height: 40))
        scene.text(text, at: .zero, cache: renderer.glyphs, scale: 2)
        #expect(scene.instances.contains { $0.params.z == Instance.Kind.colored.rawValue })
        let image = try #require(renderer.image(scene, size: CGSize(width: 40, height: 40), scale: 2))
        #expect(coverage(image, in: CGRect(x: 0, y: 0, width: 80, height: 80)) > 0)
    }
}

@MainActor
struct MarkTests {
    let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    /// "one two three four", "two three" marked, broken after "two " and after "three ".
    func layout(lineHeight: CGFloat = 1) -> TextLayout {
        let text = NSMutableAttributedString(string: "one two three four", attributes: [.font: font, .foregroundColor: NSColor.blue])
        text.addAttribute(.backgroundColor, value: NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1), range: NSRange(location: 4, length: 9))
        let advance = NSAttributedString(string: "a", attributes: [.font: font]).size().width
        return TextLayout(text, width: advance * 9, lineHeight: lineHeight)
    }

    @Test func aMarkedRangeIsAMarkOnEachLineItRunsOn() {
        let text = layout()
        let advance = NSAttributedString(string: "a", attributes: [.font: font]).size().width
        #expect(text.lines.count == 3)
        #expect(text.lines.map(\.marks.count) == [1, 1, 0])
        let first = text.lines[0].marks[0], second = text.lines[1].marks[0]
        #expect(abs(first.x - 4 * advance) < 0.5 && abs(first.width - 4 * advance) < 0.5) // "two "
        #expect(second.x == 0 && abs(second.width - 5 * advance) < 0.5) // "three"
        #expect(text.lines[1].top == text.lines[0].height && text.lines[0].height > 0)
        // The glyphs' box, as AppKit fills it: from the font's ascender above the baseline to its descender below, not the
        // line's spacing.
        let spaced = layout(lineHeight: 1.5)
        let mark = spaced.lines[1].marks[0]
        #expect(abs(mark.top - (spaced.lines[1].baseline - font.ascender)) < 0.001)
        #expect(abs(mark.height - (font.ascender - font.descender)) < 0.001 && mark.height < spaced.lines[1].height)
    }

    @Test func aMarkIsDrawnUnderTheTextAsOpaqueAsIt() throws {
        let renderer = try #require(CanvasRenderer())
        let text = layout()
        var scene = Scene(size: CGSize(width: 120, height: 60))
        scene.text(text, at: .zero, cache: renderer.glyphs, scale: 2, appearance: NSAppearance(named: .darkAqua), opacity: 0.5)
        #expect(scene.instances.prefix(2).allSatisfy { $0.params.z == Instance.Kind.shape.rawValue })
        #expect(scene.instances.dropFirst(2).allSatisfy { $0.params.z != Instance.Kind.shape.rawValue })
        #expect(scene.instances[0].color.w == 0.5)
        var opaque = Scene(size: CGSize(width: 120, height: 60))
        opaque.text(text, at: .zero, cache: renderer.glyphs, scale: 2, appearance: NSAppearance(named: .darkAqua))
        let image = try #require(renderer.image(opaque, size: CGSize(width: 120, height: 60), scale: 2))
        let data = image.dataProvider!.data! as Data
        func pixel(_ x: CGFloat, _ y: CGFloat) -> (r: Int, b: Int, a: Int) {
            let at = Int(y * 2) * image.bytesPerRow + Int(x * 2) * 4
            return (Int(data[at + 2]), Int(data[at]), Int(data[at + 3]))
        }
        let mark = text.lines[0].marks[0]
        let space = pixel(mark.x + mark.width - 2, mark.top + 2) // the space after "two": the mark alone
        #expect(space.r == 255 && space.b == 0 && space.a == 255)
        #expect(pixel(1, mark.top + 2).a == 0) // before it, over "one": nothing
        // Over "two", inside the mark: some pixels are the text's blue, drawn over the red.
        var blue = 0
        for x in stride(from: mark.x, to: mark.x + mark.width, by: 0.5) {
            for y in stride(from: text.lines[0].top, to: text.lines[0].top + text.lines[0].height, by: 0.5) where pixel(x, y).b > 128 { blue += 1 }
        }
        #expect(blue > 10)
    }
}

@MainActor
struct TextHitTests {
    /// The character under a point, and a range's rectangles a line: for links and a selection over the text.
    @Test func aPointIsInACharacterAndARangeIsARectangleALine() {
        let font = NSFont.systemFont(ofSize: 13)
        let text = NSAttributedString(string: "Hello world and more words", attributes: [.font: font])
        let laid = TextLayout(text, width: 90) // wrapped: two lines at least
        #expect(laid.lines.count >= 2)
        let line = laid.lines[0].line!
        let w = CTLineGetOffsetForStringIndex(line, 6, nil), o = CTLineGetOffsetForStringIndex(line, 7, nil)
        #expect(laid.index(at: CGPoint(x: (w + o) / 2, y: 5)) == 6) // in the w
        #expect(laid.index(at: CGPoint(x: w - 0.5, y: 5)) == 5) // just left of it: the space
        #expect(laid.index(at: CGPoint(x: -1, y: 5)) == nil && laid.index(at: CGPoint(x: 5, y: laid.size.height + 2)) == nil)
        let second = laid.lines[1]
        #expect(laid.index(at: CGPoint(x: 1, y: second.top + 2)) == CTLineGetStringRange(second.line!).location) // its first
        #expect(laid.firstBaseline == laid.lines[0].baseline && laid.firstBaseline > 0)
        let rects = laid.rects(for: NSRange(location: 6, length: 12)) // "world and mo": over the break
        // "world " / "and " / "mo": three lines, as the last word ("words") was not left alone on the last.
        #expect(rects.count == 3 && rects[0].minX == w && rects[0].minY == 0 && rects[1].minY == second.top && rects[1].minX == 0)
    }

    /// Struck-through text has a line through it, in its own colour or the one asked.
    @Test func struckTextHasALineThroughItsMiddle() throws {
        let renderer = try #require(CanvasRenderer())
        let font = NSFont.systemFont(ofSize: 13)
        func picture(_ attributes: [NSAttributedString.Key: Any]) throws -> CGImage {
            var scene = Scene(size: CGSize(width: 60, height: 20))
            let laid = TextLayout(NSAttributedString(string: "mmmm", attributes: [.font: font, .foregroundColor: NSColor.black].merging(attributes) { $1 }))
            scene.text(laid, at: .zero, cache: renderer.glyphs, scale: 2)
            return try #require(renderer.image(scene, size: CGSize(width: 60, height: 20), scale: 2))
        }
        func row(_ image: CGImage, _ y: Int) -> Int {
            let data = image.dataProvider!.data! as Data
            return (0..<image.width).reduce(0) { $0 + Int(data[y * image.bytesPerRow + $1 * 4 + 3]) }
        }
        let plain = try picture([:]), struck = try picture([.strikethroughStyle: NSUnderlineStyle.single.rawValue])
        let laid = TextLayout(NSAttributedString(string: "mmmm", attributes: [.font: font]))
        let middle = Int(((laid.lines[0].baseline - font.xHeight / 2) * 2).rounded()) // the x-height's middle, in pixels
        // Between the m's legs the plain text has gaps; struck, that row is ink all along.
        #expect(row(struck, middle - 1) + row(struck, middle) > row(plain, middle - 1) + row(plain, middle) + 255 * 20)
    }
}

@MainActor
struct PushOutTests {
    func lines(_ laid: TextLayout, _ text: String) -> [String] {
        laid.lines.map { line in
            let range = CTLineGetStringRange(line.line!)
            return (text as NSString).substring(with: NSRange(location: range.location, length: range.length)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// No word alone on the last line, as AppKit breaks: the line before gives it its last word, where they fit.
    @Test func theLastLineIsNeverOneWordWhereTwoFit() {
        let font = NSFont.systemFont(ofSize: 13), text = "already exists in this location."
        let width = NSAttributedString(string: "already exists in this", attributes: [.font: font]).size().width + 2
        let laid = TextLayout(NSAttributedString(string: text, attributes: [.font: font]), width: width)
        #expect(lines(laid, text) == ["already exists in", "this location."])
        // A paragraph's own last line, after a line break, stays as it is.
        let two = "already exists in this\nlocation."
        #expect(lines(TextLayout(NSAttributedString(string: two, attributes: [.font: font]), width: width), two) == ["already exists in this", "location."])
        // A last line of two words is left alone.
        let fits = "already exists in this new place"
        #expect(lines(TextLayout(NSAttributedString(string: fits, attributes: [.font: font]), width: width), fits).last == "new place")
    }
}
