// Soltz: the gutter drawn on the canvas (GutterView+Canvas.swift).
import AppKit
@testable import CodeEditSourceEditor
import CodeEditTextView
import SoltzLanguages
import SoltzCanvas
import Testing

@MainActor @Suite(.serialized)
struct GutterCanvasTests {
    private static let text = (1...300).map { "line \($0): let value = \($0)" }.joined(separator: "\n")

    private func editor(canvas: Bool) -> (window: NSWindow, controller: TextViewController) {
        let was = TextCanvas.isOn
        TextCanvas.isOn = canvas
        defer { TextCanvas.isOn = was }
        func plain(_ color: NSColor) -> EditorTheme.Attribute { .init(color: color) }
        let theme = EditorTheme(text: plain(.labelColor), insertionPoint: .controlAccentColor, invisibles: plain(.tertiaryLabelColor),
                                background: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0), lineHighlight: NSColor.labelColor.withAlphaComponent(0.06),
                                selection: .selectedTextBackgroundColor, keywords: plain(.systemPink), commands: plain(.systemTeal), types: plain(.systemBlue),
                                attributes: plain(.systemBrown), variables: plain(.systemCyan), values: plain(.systemPurple), numbers: plain(.systemYellow),
                                strings: plain(.systemRed), characters: plain(.systemYellow), comments: plain(.systemGray))
        let configuration = SourceEditorConfiguration(
            appearance: .init(theme: theme, font: .monospacedSystemFont(ofSize: 12, weight: .regular), lineHeightMultiple: 1.25, wrapLines: false),
            peripherals: .init(showMinimap: false, showFoldingRibbon: false))
        let controller = TextViewController(string: Self.text, language: .plainText, configuration: configuration, cursorPositions: [],
                                            highlightProviders: [])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 500, height: 320))
        controller.view.layoutSubtreeIfNeeded()
        controller.textView.layout()
        controller.gutterView.needsDisplay = true
        return (window, controller)
    }

    /// Where a picture's ink is, in pixels, and how much.
    private func box(_ image: CGImage) -> (rect: CGRect, ink: Int) {
        let data = image.dataProvider!.data! as Data
        var (minX, minY, maxX, maxY, ink) = (Int.max, Int.max, -1, -1, 0)
        for y in 0..<image.height {
            for x in 0..<image.width {
                let a = Int(data[y * image.bytesPerRow + x * 4 + 3])
                guard a > 0 else { continue }
                (minX, minY, maxX, maxY, ink) = (min(minX, x), min(minY, y), max(maxX, x), max(maxY, y), ink + a)
            }
        }
        return (CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1), ink)
    }

    @Test func theGutterIsACanvasOnlyWhileTheSwitchIsOn() {
        let on = editor(canvas: true), off = editor(canvas: false)
        #expect(on.controller.gutterView.canvas != nil && on.controller.gutterView.wantsUpdateLayer)
        #expect(off.controller.gutterView.canvas == nil && !off.controller.gutterView.wantsUpdateLayer)
        _ = (on.window, off.window)
    }

    @Test func itsNumbersAreWhereAndAsTheGutterDrewThem() throws {
        let on = editor(canvas: true), off = editor(canvas: false)
        _ = (on.window, off.window)
        for controller in [on.controller, off.controller] { controller.textView.selectionManager.setSelectedRanges([]) }
        let canvas = try #require(on.controller.gutterView.canvas)
        on.controller.gutterView.followScroll()
        let drawn = box(try #require(canvas.image(scale: 2)))
        // The old gutter's own drawing of the same part, into a picture of the same size.
        let gutter: GutterView = try #require(off.controller.gutterView), sight = canvas.frame
        let size = (Int(sight.width * 2), Int(sight.height * 2))
        let context = try #require(CGContext(data: nil, width: size.0, height: size.1, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.scaleBy(x: 2, y: 2)
        context.translateBy(x: 0, y: sight.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -sight.minX, y: -sight.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        gutter.effectiveAppearance.performAsCurrentDrawingAppearance { gutter.draw(sight) }
        NSGraphicsContext.restoreGraphicsState()
        let old = box(try #require(context.makeImage()))
        #expect(drawn.ink > 1000)
        for (a, b) in [(drawn.rect.minX, old.rect.minX), (drawn.rect.minY, old.rect.minY), (drawn.rect.maxX, old.rect.maxX), (drawn.rect.maxY, old.rect.maxY)] {
            #expect(abs(a - b) <= 1, "canvas \(drawn.rect), gutter \(old.rect)")
        }
        #expect(abs(Double(drawn.ink) / Double(old.ink) - 1) < 0.15, "ink \(drawn.ink) against \(old.ink)")
    }

    @Test func aScrollMovesTheGuttersCanvasWithTheTextsAtTheNextRefresh() throws {
        let on = editor(canvas: true)
        on.window.orderFrontRegardless()
        defer { on.window.orderOut(nil) }
        let canvas = try #require(on.controller.gutterView.canvas)
        let text = try #require(on.controller.textView.subviews.first { $0 is CanvasView } as? CanvasView)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3)) // the first frames drawn and let go
        let (gutterFrames, textFrames) = (canvas.framesDrawn, text.framesDrawn)
        on.controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 900.5))
        on.controller.scrollView.reflectScrolledClipView(on.controller.scrollView.contentView) // as a scroll view's own scroll does
        // The display's next refresh.
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        // Both moved in the same pass, each with a frame drawn for its new place: the text's over what is in sight and
        // its margins, the gutter's across its own part in sight and down as far as the text's.
        let gutter: GutterView = try #require(on.controller.gutterView)
        #expect(text.frame.minY == 900.5 - TextView.canvasMargin && canvas.frame == gutter.canvasSight,
                "gutter \(canvas.frame) of \(gutter.canvasSight), text \(text.frame), clip \(on.controller.scrollView.contentView.bounds)")
        #expect(canvas.frame.minX == gutter.visibleRect.minX && canvas.frame.width == gutter.visibleRect.width
                && canvas.frame.contains(gutter.visibleRect))
        #expect(canvas.framesDrawn == gutterFrames + 1 && text.framesDrawn == textFrames + 1, "gutter +\(canvas.framesDrawn - gutterFrames), text +\(text.framesDrawn - textFrames)")
        #expect(box(try #require(canvas.image(scale: 2))).ink > 1000)
    }
}
