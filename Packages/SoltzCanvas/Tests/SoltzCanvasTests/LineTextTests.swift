// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
@testable import SoltzCanvas
import Testing

@MainActor
struct LineTextTests {
    let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    private func pixels(_ image: CGImage) -> [UInt8] { [UInt8](image.dataProvider!.data! as Data) }

    private func alpha(_ image: CGImage, rows: Range<Int>) -> Int {
        let data = pixels(image)
        var total = 0
        for y in rows where y >= 0 && y < image.height {
            for x in 0..<image.width { total += Int(data[y * image.bytesPerRow + x * 4 + 3]) }
        }
        return total
    }

    private func ctLine(_ text: NSAttributedString) -> CTLine { CTLineCreateWithAttributedString(text) }

    @Test func aCoreTextLineIsDrawnAsTheSameTextLaidOutHereIs() throws {
        let renderer = try #require(CanvasRenderer())
        let text = NSAttributedString(string: "let x = 42 // ok", attributes: [.font: font, .foregroundColor: NSColor.systemPink])
        let size = CGSize(width: 160, height: 30)
        let layout = TextLayout(text)
        var laid = Scene(size: size), drawn = Scene(size: size)
        laid.text(layout, at: CGPoint(x: 4, y: 6), cache: renderer.glyphs, scale: 2, smoothed: false)
        drawn.line(ctLine(text), at: CGPoint(x: 4, y: 6 + layout.lines[0].baseline), cache: renderer.glyphs, scale: 2)
        #expect(drawn.count == laid.count && drawn.count > 10)
        let a = try #require(renderer.image(laid, size: size, scale: 2)), b = try #require(renderer.image(drawn, size: size, scale: 2))
        #expect(pixels(a) == pixels(b))
    }

    @Test func eachRunHasItsColourAndTheLineTheOneGivenWhereItHasNone() throws {
        let renderer = try #require(CanvasRenderer())
        let text = NSMutableAttributedString(string: "red plain", attributes: [.font: font])
        text.addAttribute(.foregroundColor, value: NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1), range: NSRange(location: 0, length: 3))
        var scene = Scene(size: CGSize(width: 120, height: 24))
        scene.line(ctLine(text), at: CGPoint(x: 2, y: 16), color: NSColor(displayP3Red: 0, green: 0, blue: 1, alpha: 1), cache: renderer.glyphs, scale: 2)
        let colours = Set(scene.instances.map { [$0.color.x, $0.color.y, $0.color.z] })
        #expect(colours == [[1, 0, 0], [0, 0, 1]])
    }

    @Test func anUnderlineAndABackgroundAreDrawnWhereTheTextSaysAndOnlyThere() throws {
        let renderer = try #require(CanvasRenderer())
        let size = CGSize(width: 120, height: 30), baseline: CGFloat = 16
        let plain = NSAttributedString(string: "marked", attributes: [.font: font])
        let marked = NSAttributedString(string: "marked", attributes: [.font: font, .underlineStyle: NSUnderlineStyle.single.rawValue])
        let marked2 = NSAttributedString(string: "marked", attributes: [.font: font, .backgroundColor: NSColor(displayP3Red: 0, green: 1, blue: 0, alpha: 0.5)])
        var a = Scene(size: size), b = Scene(size: size), c = Scene(size: size)
        a.line(ctLine(plain), at: CGPoint(x: 2, y: baseline), cache: renderer.glyphs, scale: 2)
        b.line(ctLine(marked), at: CGPoint(x: 2, y: baseline), cache: renderer.glyphs, scale: 2)
        c.line(ctLine(marked2), at: CGPoint(x: 2, y: baseline), cache: renderer.glyphs, scale: 2)
        #expect(b.count == a.count + 1 && c.count == a.count + 1)
        let plainImage = try #require(renderer.image(a, size: size, scale: 2)), underlined = try #require(renderer.image(b, size: size, scale: 2))
        // Below the baseline, under the descender-free word: only the underline's ink.
        let under = Int(baseline * 2)..<Int((baseline + 4) * 2)
        #expect(alpha(underlined, rows: under) > alpha(plainImage, rows: under))
        // The background is under the glyphs: its shape is the scene's first.
        #expect(c.instances[0].params.z == 0 && c.instances[0].color.y == 1)
    }

    @Test func ofALongLineOnlyThePartInViewIsCopiedAndDrawn() throws {
        let renderer = try #require(CanvasRenderer())
        // 200,000 characters, in runs of two colours, scrolled to their middle.
        let long = NSMutableAttributedString(string: String(repeating: "word ", count: 40_000), attributes: [.font: font])
        for start in stride(from: 0, to: long.length, by: 1000) {
            long.addAttribute(.foregroundColor, value: NSColor.systemRed, range: NSRange(location: start, length: 500))
        }
        let line = ctLine(long), advance = font.maximumAdvancement.width
        var scene = Scene(size: CGSize(width: 200, height: 20))
        let clock = ContinuousClock(), started = clock.now
        scene.line(line, at: CGPoint(x: -100_000 * advance, y: 14), cache: renderer.glyphs, scale: 2)
        let took = clock.now - started
        // About the 200 points' worth of glyphs, not 200,000.
        #expect(scene.count > 10 && scene.count < Int(200 / advance) + 12)
        #expect(scene.instances.allSatisfy { $0.rect.x > -20 && $0.rect.x < 220 })
        #expect(took < .milliseconds(20), "\(took)")
    }

    @Test func aColourIsResolvedInEachAppearanceOnce() throws {
        let renderer = try #require(CanvasRenderer())
        let text = NSAttributedString(string: "plain", attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        var dark = Scene(size: CGSize(width: 80, height: 20)), light = Scene(size: CGSize(width: 80, height: 20))
        dark.line(ctLine(text), at: CGPoint(x: 0, y: 14), cache: renderer.glyphs, scale: 2, appearance: NSAppearance(named: .darkAqua))
        light.line(ctLine(text), at: CGPoint(x: 0, y: 14), cache: renderer.glyphs, scale: 2, appearance: NSAppearance(named: .aqua))
        // The same NSColor, a colour of its own in each: white-ish in dark, black-ish in light.
        #expect(dark.instances[0].color.x > 0.9 && light.instances[0].color.x < 0.1)
    }

    @Test func glyphsOutsideTheClipAreNotLookedAt() throws {
        let renderer = try #require(CanvasRenderer())
        let long = NSAttributedString(string: String(repeating: "x", count: 400), attributes: [.font: font])
        var scene = Scene(size: CGSize(width: 100, height: 20))
        scene.line(ctLine(long), at: CGPoint(x: 0, y: 14), cache: renderer.glyphs, scale: 2)
        #expect(scene.count > 0 && scene.count < 40)
        var above = Scene(size: CGSize(width: 100, height: 20))
        above.line(ctLine(long), at: CGPoint(x: 0, y: -200), cache: renderer.glyphs, scale: 2)
        #expect(above.isEmpty)
    }
}
