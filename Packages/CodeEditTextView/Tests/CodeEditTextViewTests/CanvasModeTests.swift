// Soltz: the text view drawn on the canvas (TextView+Canvas.swift).
import AppKit
@testable import CodeEditTextView
import SoltzCanvas
import Testing

@MainActor @Suite(.serialized)
struct CanvasModeTests {
    private static let text = (1...200).map { "line \($0): let value = \($0) * 2" }.joined(separator: "\n")

    /// A text view in a scroll view in a window, the canvas on or off.
    private func editor(canvas: Bool, _ text: String = Self.text) -> (window: NSWindow, scroll: NSScrollView, view: TextView) {
        let was = TextCanvas.isOn
        TextCanvas.isOn = canvas
        defer { TextCanvas.isOn = was }
        let view = TextView(string: text, font: .monospacedSystemFont(ofSize: 12, weight: .regular), lineHeightMultiplier: 1.2, wrapLines: false)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        scroll.documentView = view
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scroll
        view.updateFrameIfNeeded()
        view.layoutSubtreeIfNeeded()
        view.layout()
        return (window, scroll, view)
    }

    private func ink(_ image: CGImage?) -> Int {
        guard let image, let data = image.dataProvider?.data as Data? else { return -1 }
        var total = 0
        for y in 0..<image.height { for x in 0..<image.width { total += Int(data[y * image.bytesPerRow + x * 4 + 3]) } }
        return total
    }

    @Test func onTheCanvasNoLineIsAViewAndTheCanvasDrawsTheText() throws {
        let (window, _, view) = editor(canvas: true)
        _ = window
        let canvas = try #require(view.textCanvas)
        #expect(!view.layoutManager.drawsLineViews)
        #expect(!view.subviews.contains { $0 is LineFragmentView })
        // The part in sight (0 to 300) and the margin under it: none above the view's top.
        #expect(canvas.frame == CGRect(x: 0, y: 0, width: view.visibleRectInClip.width, height: 300 + TextView.canvasMargin))
        let drawn = ink(canvas.image(scale: 2))
        #expect(drawn > 1000)
        // A text with nothing in sight draws nothing but what a cursor's line has.
        let (_, _, blank) = editor(canvas: true, "")
        #expect(ink(try #require(blank.textCanvas).image(scale: 2)) < drawn / 10)
    }

    @Test func aNewTextStorageKeepsTheCanvas() throws {
        // As the editor gives its view the file's own storage (`SourceEditor`): every subview goes but the canvas.
        let (window, _, view) = editor(canvas: true)
        _ = window
        let canvas = try #require(view.textCanvas)
        view.setTextStorage(NSTextStorage(string: Self.text))
        view.layout()
        #expect(canvas.superview === view && view.subviews.first === canvas)
        #expect(ink(canvas.image(scale: 2)) > 1000)
    }

    /// Lets the run loop turn for `seconds`: what a pass owes (a frame, a transaction's display) is done.
    private func spin(_ seconds: Double = 0.15) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    @Test func anEditWithNothingElseDrawsAFrame() throws {
        let (window, _, view) = editor(canvas: true)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let canvas = try #require(view.textCanvas)
        window.makeFirstResponder(view)
        spin()
        let before = canvas.framesDrawn
        view.selectionManager.setSelectedRanges([NSRange(location: 0, length: 0)])
        view.insertText("typed ", replacementRange: NSRange(location: NSNotFound, length: 0))
        spin()
        #expect(canvas.framesDrawn > before, "frames \(before) → \(canvas.framesDrawn)")
    }

    @Test func aScrollStepIsOneFrameAndAPassThatChangedNothingNone() throws {
        let (window, scroll, view) = editor(canvas: true)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let canvas = try #require(view.textCanvas)
        spin()
        var before = canvas.framesDrawn
        view.layout() // nothing laid out, nothing moved
        window.displayIfNeeded()
        spin()
        #expect(canvas.framesDrawn == before, "a pass that changed nothing drew \(canvas.framesDrawn - before)")
        before = canvas.framesDrawn
        let passes = view.layoutManager.layoutPasses
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        window.displayIfNeeded()
        spin(0.1)
        #expect(canvas.framesDrawn == before + 1, "a scroll step drew \(canvas.framesDrawn - before)")
        // Laid out once: no pass of the window's layout after it (the canvas moving marks no layout).
        #expect(view.layoutManager.layoutPasses == passes + 1, "a scroll step laid out \(view.layoutManager.layoutPasses - passes) times")
    }

    @Test func offTheCanvasEachLineIsAViewAsBefore() {
        let (window, _, view) = editor(canvas: false)
        _ = window
        #expect(view.textCanvas == nil && view.layoutManager.drawsLineViews)
        #expect(view.subviews.contains { $0 is LineFragmentView })
        #expect(!view.wantsUpdateLayer)
    }

    @Test func theCanvasFollowsAScrollAtTheNextRefreshLayingOutOnce() throws {
        let (window, scroll, view) = editor(canvas: true)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let canvas = try #require(view.textCanvas)
        spin()
        let (passes, frames) = (view.layoutManager.layoutPasses, canvas.framesDrawn)
        // Three events of a trackpad's before the display's refresh: one layout pass and one frame follow them.
        for y in [400.0, 700.0, 1000.5] { scroll.contentView.scroll(to: NSPoint(x: 0, y: y)) }
        spin(0.1)
        #expect(canvas.frame == view.visibleRectInClip.insetBy(dx: 0, dy: -TextView.canvasMargin) && canvas.frame.minY == 700.5)
        #expect(view.layoutManager.layoutPasses == passes + 1, "layout passes: \(view.layoutManager.layoutPasses - passes)")
        #expect(canvas.framesDrawn == frames + 1, "frames: \(canvas.framesDrawn - frames)")
        #expect(ink(canvas.image(scale: 2)) > 1000)
    }

    /// Where a picture's ink is, in pixels, and how much of it there is.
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

    @Test func aLineIsDrawnWhereAndAsItsLayerDrewIt() throws {
        let (window, _, view) = editor(canvas: true, "let value = 42 // the answer, Ag")
        _ = window
        let canvas = try #require(view.textCanvas)
        view.selectionManager.setSelectedRanges([]) // no cursor's band: the text alone
        let drawn = box(try #require(canvas.image(scale: 2)))
        // The same fragment as `LineFragmentView.updateLayer` drew it, into a picture of the canvas's size.
        let position = try #require(view.layoutManager.textLineForIndex(0)), fragment = try #require(position.data.lineFragments.first?.data)
        let (width, height) = (Int(canvas.bounds.width * 2), Int(canvas.bounds.height * 2))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.scaleBy(x: 2, y: 2)
        context.translateBy(x: 0, y: canvas.bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: view.layoutManager.edgeInsets.left, y: position.yPos - canvas.frame.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        canvas.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.layoutManager.lineFragmentRenderer.draw(lineFragment: fragment, in: context, yPos: 0)
        }
        NSGraphicsContext.restoreGraphicsState()
        let layer = box(try #require(context.makeImage()))
        // Within a pixel of where it was, and as much ink to a tenth.
        for (a, b) in [(drawn.rect.minX, layer.rect.minX), (drawn.rect.minY, layer.rect.minY), (drawn.rect.maxX, layer.rect.maxX), (drawn.rect.maxY, layer.rect.maxY)] {
            #expect(abs(a - b) <= 1, "canvas \(drawn.rect), layer \(layer.rect)")
        }
        #expect(abs(Double(drawn.ink) / Double(layer.ink) - 1) < 0.1, "ink \(drawn.ink) against \(layer.ink)")
    }

    @Test func theCursorsLineAndASelectionAreFilledAsTheViewFilledThem() throws {
        let (window, _, view) = editor(canvas: true)
        _ = window
        let sight = try #require(view.textCanvas).frame
        view.selectionManager.setSelectedRanges([NSRange(location: 5, length: 0)])
        let band = view.selectionManager.canvasFills(in: sight)
        #expect(band.count == 1 && band[0].1 == view.selectionManager.selectedLineBackgroundColor && band[0].0.minY == 0)
        view.selectionManager.setSelectedRanges([NSRange(location: 0, length: 60)]) // across a line's end
        let selected = view.selectionManager.canvasFills(in: sight)
        #expect(selected.count >= 2 && selected.allSatisfy { $0.1 == view.selectionManager.selectionBackgroundColor.grayscale })
    }
}

@MainActor @Suite(.serialized)
struct CanvasOverscanTests {
    private static let text = (1...400).map { "line \($0): let value = \($0) * 2" }.joined(separator: "\n")

    private func editor() -> (window: NSWindow, scroll: NSScrollView, view: TextView) {
        let was = TextCanvas.isOn
        TextCanvas.isOn = true
        defer { TextCanvas.isOn = was }
        let view = TextView(string: Self.text, font: .monospacedSystemFont(ofSize: 12, weight: .regular), lineHeightMultiplier: 1.2, wrapLines: false)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        scroll.documentView = view
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = scroll
        view.updateFrameIfNeeded()
        view.layoutSubtreeIfNeeded()
        view.layout()
        window.orderFrontRegardless()
        return (window, scroll, view)
    }

    private func spin(_ seconds: Double = 0.15) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    @Test func aScrollWithinTheMarginDrawsNothingTheCanvasMovingWithTheText() throws {
        let (window, scroll, view) = editor()
        defer { window.orderOut(nil) }
        let canvas = try #require(view.textCanvas)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 600)) // placed: 300 to 1200 round 600 to 900
        spin()
        let (frame, frames) = (canvas.frame, canvas.framesDrawn)
        #expect(frame == view.visibleRectInClip.insetBy(dx: 0, dy: -TextView.canvasMargin))
        for y in [620.0, 680.0, 740.5] { // within the slack: the picture is right where it is
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            spin(0.05)
        }
        #expect(canvas.frame == frame && canvas.framesDrawn == frames, "moved to \(canvas.frame), drew \(canvas.framesDrawn - frames)")
        #expect(canvas.frame.contains(view.visibleRectInClip))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 800)) // its bottom now under 150 from the canvas's: placed again
        spin()
        #expect(canvas.frame == view.visibleRectInClip.insetBy(dx: 0, dy: -TextView.canvasMargin) && canvas.framesDrawn == frames + 1)
    }

    @Test func aJumpToTheEndAndAResizeAreCoveredWithNoBlankBand() throws {
        let (window, scroll, view) = editor()
        defer { window.orderOut(nil) }
        let canvas = try #require(view.textCanvas)
        spin()
        // A jump to the end (⌘↓ ends so): the clip view straight to the view's bottom, thousands of points away.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: view.bounds.maxY - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        spin()
        let end = view.visibleRectInClip
        #expect(canvas.frame.contains(end) && canvas.frame.maxY == view.bounds.maxY, "canvas \(canvas.frame), sight \(end), view \(view.bounds)")
        #expect(canvas.frame.minY == end.minY - TextView.canvasMargin)
        window.setContentSize(NSSize(width: 520, height: 360)) // a resize: across as wide as the part in sight
        view.layoutSubtreeIfNeeded()
        view.layout()
        spin()
        #expect(canvas.frame.width == view.visibleRectInClip.width && canvas.frame.contains(view.visibleRectInClip))
        let frames = canvas.framesDrawn
        view.selectionManager.setSelectedRanges([NSRange(location: view.textStorage.length, length: 0)])
        view.insertText("typed", replacementRange: NSRange(location: NSNotFound, length: 0)) // typing: drawn as before
        spin()
        #expect(canvas.framesDrawn > frames)
        _ = scroll
    }
}

private extension TextView {
    /// The part of the view in sight in its clip view.
    var visibleRectInClip: CGRect { enclosingScrollView?.contentView.bounds.intersection(bounds) ?? .zero }
}
