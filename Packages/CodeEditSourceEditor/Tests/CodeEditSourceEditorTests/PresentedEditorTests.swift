// Soltz: what the window server shows of the editor on the canvas: its text and its gutter's numbers, on screen.
import AppKit
@testable import CodeEditSourceEditor
import CodeEditTextView
import SoltzLanguages
import SoltzCanvas
import Testing

@MainActor @Suite(.serialized)
struct PresentedEditorTests {
    static func shot(_ window: NSWindow) -> CGImage? {
        typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
        let ids = [UnsafeRawPointer(bitPattern: UInt(window.windowNumber))]
        guard let array = ids.withUnsafeBufferPointer({ CFArrayCreate(nil, UnsafeMutablePointer(mutating: $0.baseAddress), $0.count, nil) }) else { return nil }
        return unsafeBitCast(symbol, to: Capture.self)(.null, array, 1 << 0 | 1 << 3)?.takeRetainedValue()
    }

    /// Light pixels (text on a dark ground) in `rect` of `view`, in the window's capture; dark ones (`dark`) on a light.
    static func ink(_ image: CGImage, _ view: NSView, _ rect: CGRect, dark: Bool = false) -> Int {
        guard let window = view.window, let data = image.dataProvider?.data as Data? else { return -1 }
        let scale = CGFloat(image.width) / window.frame.width
        let inWindow = view.convert(rect, to: nil) // from the window's bottom left
        let x0 = max(Int(inWindow.minX * scale), 0), x1 = min(Int(inWindow.maxX * scale), image.width)
        let y0 = max(Int((window.frame.height - inWindow.maxY) * scale), 0), y1 = min(Int((window.frame.height - inWindow.minY) * scale), image.height)
        guard x0 < x1, y0 < y1 else { return 0 }
        var total = 0
        for y in y0..<y1 { for x in x0..<x1 where dark ? data[y * image.bytesPerRow + x * 4 + 1] < 180 : data[y * image.bytesPerRow + x * 4 + 1] > 60 { total += 1 } }
        return total
    }

    @Test func theTextAndTheNumbersAreOnScreen() throws {
        func plain(_ color: NSColor) -> EditorTheme.Attribute { .init(color: color) }
        let theme = EditorTheme(text: plain(.labelColor), insertionPoint: .controlAccentColor, invisibles: plain(.tertiaryLabelColor),
                                background: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0), lineHighlight: NSColor.labelColor.withAlphaComponent(0.06),
                                selection: .selectedTextBackgroundColor, keywords: plain(.systemPink), commands: plain(.systemTeal), types: plain(.systemBlue),
                                attributes: plain(.systemBrown), variables: plain(.systemCyan), values: plain(.systemPurple), numbers: plain(.systemYellow),
                                strings: plain(.systemRed), characters: plain(.systemYellow), comments: plain(.systemGray))
        let configuration = SourceEditorConfiguration(
            appearance: .init(theme: theme, font: .monospacedSystemFont(ofSize: 12, weight: .regular), lineHeightMultiple: 1.25, wrapLines: false),
            peripherals: .init(showMinimap: false, showFoldingRibbon: false))
        let text = (1...14).map { "let value\($0) = \($0) * 2 // line \($0)" }.joined(separator: "\n")
        let controller = TextViewController(string: text, language: .plainText, configuration: configuration, cursorPositions: [],
                                            highlightProviders: [])
        let screen = try #require(NSScreen.main)
        let window = NSWindow(contentRect: CGRect(origin: screen.visibleFrame.origin, size: CGSize(width: 500, height: 320)), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 500, height: 320))
        window.level = .screenSaver // over every other window on this desktop: a covered window has no drawables
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
        let image = try #require(Self.shot(window))
        let view = controller.textView!, gutter = controller.gutterView!
        // The text's part in sight, right of the gutter that lies over it, and the gutter's.
        let gutterRight = view.convert(gutter.bounds, from: gutter).maxX
        let sight = view.visibleRect
        let lines = sight.divided(atDistance: max(gutterRight - sight.minX, 0), from: .minXEdge).remainder
        let textInk = Self.ink(image, view, lines), numbers = Self.ink(image, gutter, gutter.visibleRect)
        // Presented, not only pictured: the canvas's own picture had the text while the screen showed none (its surface
        // left 0 by autoresizing from a 0 size).
        #expect(numbers > 300 && textInk > 5000, "on screen: the text's \(textInk) light pixels, the numbers' \(numbers)")

        // The appearance turned light, as the app's Settings and its captures turn it: the text (its colour the label's,
        // which follows the appearance) is drawn again, dark on the light ground. Frames drawn in AppKit's display pass of
        // the change went with a transaction that never showed them, and the dark picture stayed (light text on the
        // light glass) while the canvas's own picture was right.
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .white
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
        let after = try #require(Self.shot(window))
        let lightText = Self.ink(after, view, lines, dark: true)
        #expect(lightText > 5000, "light: the text's \(lightText) dark pixels")
        // And given its light theme, as the app's palette gives it (`EditorPalette.theme(dark:)`): the numbers too (the
        // gutter's colour is the theme's at a third, made when the theme is given: `withAlphaComponent` keeps it).
        var light = configuration
        light.appearance.theme.text = plain(.black)
        controller.configuration = light
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
        let themed = try #require(Self.shot(window))
        let lightNumbers = Self.ink(themed, gutter, gutter.visibleRect, dark: true)
        #expect(lightNumbers > 300, "light: the numbers' \(lightNumbers) dark pixels")
    }
}
