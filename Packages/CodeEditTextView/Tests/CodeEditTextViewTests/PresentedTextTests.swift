// Soltz: what the window server shows of the text view on the canvas, not the canvas's own picture of it.
import AppKit
@testable import CodeEditTextView
import SoltzCanvas
import Testing

@MainActor @Suite(.serialized)
struct PresentedTextTests {
    /// The window as the window server composites it (an app may picture its own windows; the call is obsoleted in the
    /// SDK, so it is looked up at run time, as the app's capture harness does).
    static func shot(_ window: NSWindow) -> CGImage? {
        typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
        let ids = [UnsafeRawPointer(bitPattern: UInt(window.windowNumber))]
        guard let array = ids.withUnsafeBufferPointer({ CFArrayCreate(nil, UnsafeMutablePointer(mutating: $0.baseAddress), $0.count, nil) }) else { return nil }
        return unsafeBitCast(symbol, to: Capture.self)(.null, array, 1 << 0 | 1 << 3)?.takeRetainedValue()
    }

    /// How far the pixels in `rect` (of the window's content, from its top) are from the window's background, summed.
    static func ink(_ image: CGImage, in rect: CGRect, window: NSWindow) -> Int {
        let scale = CGFloat(image.width) / window.frame.width
        let top = (window.frame.height - window.contentLayoutRect.height) * scale // the title bar
        guard let data = image.dataProvider?.data as Data? else { return -1 }
        let bytes = image.bitsPerPixel / 8
        var total = 0
        let x0 = Int(rect.minX * scale), x1 = min(Int(rect.maxX * scale), image.width)
        let y0 = Int(top + rect.minY * scale), y1 = min(Int(top + rect.maxY * scale), image.height)
        guard x0 < x1, y0 < y1 else { return 0 }
        for y in y0..<y1 { for x in x0..<x1 { total += 255 - Int(data[y * image.bytesPerRow + x * bytes + 1]) } } // dark on white
        return total
    }

    func turn(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

    @Test(arguments: [false, true])
    func theTextIsOnScreenWhereItIsInSight(scrolled: Bool) throws {
        let text = (1...(scrolled ? 300 : 14)).map { "line \($0): let value = \($0) * 2" }.joined(separator: "\n")
        let view = TextView(string: text, font: .monospacedSystemFont(ofSize: 13, weight: .regular), textColor: .black,
                            lineHeightMultiplier: 1.2, wrapLines: false)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        scroll.documentView = view
        let screen = try #require(NSScreen.main)
        let window = NSWindow(contentRect: CGRect(origin: screen.visibleFrame.origin, size: scroll.frame.size), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .white
        window.contentView = scroll
        window.level = .screenSaver // over every other window on this desktop: a covered window has no drawables
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        view.updateFrameIfNeeded()
        view.layoutSubtreeIfNeeded()
        turn(0.4)
        if scrolled {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 2000))
            scroll.reflectScrolledClipView(scroll.contentView)
            turn(0.4)
        }
        #expect(view.textCanvas != nil)
        let image = try #require(Self.shot(window))
        let shown = Self.ink(image, in: CGRect(x: 0, y: 0, width: 400, height: 300), window: window)
        #expect(shown > 100_000, "the text area's ink on screen: \(shown)")
    }
}
