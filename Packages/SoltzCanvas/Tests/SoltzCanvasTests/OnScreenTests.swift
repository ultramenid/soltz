// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
@testable import SoltzCanvas
import Testing

/// What the window server shows of a canvas, not the canvas's own picture of it: frames drawn but never shown left the
/// old picture on screen (the light appearance's window with the dark one's canvases).
@MainActor @Suite(.serialized)
struct OnScreenTests {
    static func shot(_ window: NSWindow) -> CGImage? {
        typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
        let ids = [UnsafeRawPointer(bitPattern: UInt(window.windowNumber))]
        guard let array = ids.withUnsafeBufferPointer({ CFArrayCreate(nil, UnsafeMutablePointer(mutating: $0.baseAddress), $0.count, nil) }) else { return nil }
        return unsafeBitCast(symbol, to: Capture.self)(.null, array, 1 << 0 | 1 << 3)?.takeRetainedValue()
    }

    /// Pixels darker than 100 (dark text on a light ground), or lighter than 160 (light on dark).
    static func count(_ image: CGImage, dark: Bool) -> Int {
        guard let data = image.dataProvider?.data as Data? else { return -1 }
        var total = 0
        for y in 40..<image.height { for x in 0..<image.width {
            let g = data[y * image.bytesPerRow + x * 4 + 1]
            if dark ? g < 100 : g > 160 { total += 1 }
        } }
        return total
    }

    func turn(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

    /// A list of words in the label's colour, in a titled window clear of other tests' (the screen's middle).
    func window(overscan: CGFloat, transaction: Bool) throws -> (NSWindow, CanvasView, ListElement) {
        let screen = try #require(NSScreen.main)
        let window = NSWindow(contentRect: CGRect(x: screen.visibleFrame.midX - 150, y: screen.visibleFrame.midY + 100, width: 300, height: 200),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        window.contentView = view
        let list = ListElement()
        list.rowHeight = 24
        list.rowCount = 40
        let font = NSFont.systemFont(ofSize: 15, weight: .bold)
        list.paintRow = { index, rect, _, scene, context in
            scene.text(TextLayout("Word number \(index) of the list", font: font), at: CGPoint(x: rect.minX + 8, y: rect.minY + 3), cache: context.cache,
                       scale: context.scale, appearance: context.appearance)
        }
        view.root = list
        list.overscan = overscan
        view.presentsWithTransaction = transaction
        window.level = .screenSaver // over every other window on this desktop: a covered window has no drawables
        window.orderFrontRegardless()
        return (window, view, list)
    }

    @Test(arguments: [(0.0, false), (0.0, true), (300.0, false)])
    func anAppearanceFlipIsShown(overscan: CGFloat, transaction: Bool) throws {
        let (window, _, _) = try window(overscan: overscan, transaction: transaction)
        defer { window.orderOut(nil) }
        turn(0.5)
        let dark = try #require(Self.shot(window))
        #expect(Self.count(dark, dark: false) > 2000, "dark: light text")
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .white
        turn(0.5)
        let light = try #require(Self.shot(window))
        let ink = Self.count(light, dark: true)
        #expect(ink > 2000, "light, overscan \(overscan), transaction \(transaction): \(ink) dark pixels")
    }

    /// A motion under way when the window resigns key (an alert over it) steps to its end, and its end is shown.
    @Test func aMotionGoesOnToItsEndWhenTheWindowIsNotKey() throws {
        let (window, view, list) = try window(overscan: 300, transaction: false)
        defer { window.orderOut(nil) }
        turn(0.5)
        let fade = Spring<CGFloat>(0, response: 0.3)
        list.paintRow = { index, rect, _, scene, context in
            if index == 0 { scene.shape(CGRect(x: rect.minX, y: rect.minY, width: 300 * fade.value, height: rect.height), fill: CanvasColor(r: 1, g: 1, b: 1)) }
        }
        fade.onChange = { _ in view.setNeedsFrame() }
        fade.move(to: 1, in: view)
        window.resignKey()
        turn(0.8)
        #expect(!fade.isMoving && fade.value == 1)
        let shown = try #require(Self.shot(window))
        #expect(Self.count(shown, dark: false) > 300 * 2 * 24 * 2 / 2, "the bar at its full width, on screen") // at least half its pixels
    }
}
