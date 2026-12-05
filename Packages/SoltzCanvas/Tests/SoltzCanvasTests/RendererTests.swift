// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
@testable import SoltzCanvas
import Testing

/// A picture's pixel, premultiplied, 0 to 255 each: blue, green, red, alpha as stored, given back as r, g, b, a.
private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    let data = image.dataProvider!.data! as Data
    let at = y * image.bytesPerRow + x * 4
    return (Int(data[at + 2]), Int(data[at + 1]), Int(data[at]), Int(data[at + 3]))
}

private let red = CanvasColor(r: 1, g: 0, b: 0)
private let blue = CanvasColor(r: 0, g: 0, b: 1)

@MainActor
struct RendererTests {
    let renderer = CanvasRenderer()!

    @Test func aRectangleFillsItsPixelsAndNoOthers() throws {
        var scene = Scene(size: CGSize(width: 20, height: 20))
        scene.shape(CGRect(x: 5, y: 5, width: 10, height: 10), fill: red)
        let image = try #require(renderer.image(scene, size: CGSize(width: 20, height: 20), scale: 2))
        #expect(image.width == 40 && image.height == 40)
        #expect(pixel(image, 20, 20) == (255, 0, 0, 255)) // the middle
        #expect(pixel(image, 10, 10) == (255, 0, 0, 255)) // its top left pixel, inside
        #expect(pixel(image, 9, 20).a == 0) // left of it
        #expect(pixel(image, 30, 20).a == 0) // right of it: 5 + 10 points is pixel 30
        #expect(pixel(image, 20, 9).a == 0) // above: y grows downward, as in a flipped view
    }

    @Test func roundedCornersAreClearAndItsEdgesSoft() throws {
        var scene = Scene(size: CGSize(width: 20, height: 20))
        scene.shape(CGRect(x: 0, y: 0, width: 20, height: 20), radius: 10, fill: red)
        let image = try #require(renderer.image(scene, size: CGSize(width: 20, height: 20), scale: 2))
        #expect(pixel(image, 1, 1).a == 0) // the corner, outside the circle
        #expect(pixel(image, 20, 20).a == 255)
        let edge = pixel(image, 20, 0).a // the top of the circle: partly covered
        #expect(edge > 0 && edge <= 255)
    }

    @Test func aBorderIsInsideTheEdgeAndTheFillWithin() throws {
        var scene = Scene(size: CGSize(width: 20, height: 20))
        scene.shape(CGRect(x: 0, y: 0, width: 20, height: 20), fill: red, border: blue, width: 2)
        let image = try #require(renderer.image(scene, size: CGSize(width: 20, height: 20), scale: 2))
        #expect(pixel(image, 1, 20) == (0, 0, 255, 255)) // 2 points = 4 pixels of border
        #expect(pixel(image, 3, 20) == (0, 0, 255, 255))
        #expect(pixel(image, 20, 20) == (255, 0, 0, 255))
    }

    @Test func laterShapesAreOverEarlierOnesAndTranslucentOnesBlend() throws {
        var scene = Scene(size: CGSize(width: 10, height: 10))
        scene.shape(CGRect(x: 0, y: 0, width: 10, height: 10), fill: red)
        scene.shape(CGRect(x: 0, y: 0, width: 10, height: 10), fill: blue.opacity(0.5))
        let image = try #require(renderer.image(scene, size: CGSize(width: 10, height: 10), scale: 1))
        let p = pixel(image, 5, 5)
        #expect(abs(p.r - 128) <= 1 && p.g == 0 && abs(p.b - 128) <= 1 && p.a == 255)
    }

    @Test func aClipCutsWhatIsDrawnAndNestedClipsIntersect() throws {
        var scene = Scene(size: CGSize(width: 20, height: 20))
        scene.pushClip(CGRect(x: 0, y: 0, width: 10, height: 20))
        scene.pushClip(CGRect(x: 5, y: 0, width: 15, height: 20)) // with the first: 5 to 10
        scene.shape(CGRect(x: 0, y: 0, width: 20, height: 20), fill: red)
        scene.popClip()
        scene.popClip()
        scene.shape(CGRect(x: 15, y: 15, width: 5, height: 5), fill: blue) // after the clips: drawn whole
        let image = try #require(renderer.image(scene, size: CGSize(width: 20, height: 20), scale: 1))
        #expect(pixel(image, 2, 10).a == 0)
        #expect(pixel(image, 7, 10) == (255, 0, 0, 255))
        #expect(pixel(image, 12, 10).a == 0)
        #expect(pixel(image, 17, 17) == (0, 0, 255, 255))
    }

    @Test func nothingOutsideTheClipIsAddedAtAll() {
        var scene = Scene(size: CGSize(width: 20, height: 20))
        scene.shape(CGRect(x: 30, y: 30, width: 5, height: 5), fill: red)
        scene.pushClip(CGRect(x: 0, y: 0, width: 5, height: 5))
        scene.shape(CGRect(x: 10, y: 10, width: 5, height: 5), fill: red)
        #expect(scene.isEmpty) // a list's rows out of sight cost the frame nothing
    }

    @Test func theClearColourIsUnderEverything() throws {
        let image = try #require(renderer.image(Scene(size: CGSize(width: 4, height: 4)), size: CGSize(width: 4, height: 4), scale: 1,
                                                clear: CanvasColor(r: 0, g: 1, b: 0)))
        #expect(pixel(image, 2, 2) == (0, 255, 0, 255))
    }

    @Test func systemColoursResolveInTheAppearanceAskedFor() {
        let dark = NSAppearance(named: .darkAqua)!, light = NSAppearance(named: .aqua)!
        let label = (CanvasColor(.labelColor, in: dark), CanvasColor(.labelColor, in: light))
        #expect(label.0.r > 0.8 && label.1.r < 0.2) // white text in dark, black in light
        for color in [NSColor.quaternarySystemFill, .separatorColor, .secondaryLabelColor, .controlAccentColor] {
            let resolved = CanvasColor(color, in: dark)
            #expect(resolved.a > 0 && resolved.a <= 1, "\(color)")
        }
        // A fill is faint, not an opaque black.
        let fill = CanvasColor(.quaternarySystemFill, in: dark)
        #expect(fill.a < 0.3 && fill.r + fill.g + fill.b > 1)
    }
}


@MainActor
struct DisplayP3Tests {
    let renderer = CanvasRenderer()!

    /// `color` in `appearance`, as P3 components 0 to 1.
    func p3(_ color: NSColor, _ appearance: NSAppearance) -> (r: Double, g: Double, b: Double) {
        var resolved = color
        appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.displayP3)! }
        return (resolved.redComponent, resolved.greenComponent, resolved.blueComponent)
    }

    @Test func aSystemColourIsDrawnAsItsP3NotSqueezedIntoSRGB() throws {
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            let appearance = NSAppearance(named: name)!
            for color in [NSColor.systemGreen, .systemOrange] {
                let want = p3(color, appearance), canvas = CanvasColor(color, in: appearance)
                #expect(abs(Double(canvas.r) - want.r) < 1e-4 && abs(Double(canvas.g) - want.g) < 1e-4 && abs(Double(canvas.b) - want.b) < 1e-4)
                var scene = Scene(size: CGSize(width: 4, height: 4))
                scene.shape(CGRect(x: 0, y: 0, width: 4, height: 4), fill: canvas)
                let image = try #require(renderer.image(scene, size: CGSize(width: 4, height: 4), scale: 1))
                #expect(image.colorSpace?.name == CGColorSpace.displayP3)
                let p = pixel(image, 2, 2)
                #expect(abs(p.r - Int((want.r * 255).rounded())) <= 1 && abs(p.g - Int((want.g * 255).rounded())) <= 1
                        && abs(p.b - Int((want.b * 255).rounded())) <= 1, "\(color) \(name.rawValue)")
            }
        }
        // A colour outside sRGB is drawn as itself: P3's own green, which sRGB has no numbers for in 0 to 1.
        let outside = NSColor(displayP3Red: 0, green: 1, blue: 0, alpha: 1)
        #expect(CanvasColor(outside) == CanvasColor(r: 0, g: 1, b: 0))
    }

    @Test func greysAreTheSameNumbersAsBefore() {
        let dark = NSAppearance(named: .darkAqua)!, light = NSAppearance(named: .aqua)!
        for (color, appearance) in [(NSColor(white: 0.5, alpha: 1), dark), (.labelColor, dark), (.labelColor, light), (.secondaryLabelColor, dark),
                                    (.separatorColor, light), (.white, dark), (.black, light)] {
            let canvas = CanvasColor(color, in: appearance)
            var srgb = color
            appearance.performAsCurrentDrawingAppearance { srgb = color.usingColorSpace(.sRGB)! }
            #expect(abs(Double(canvas.r) - srgb.redComponent) < 1e-3 && abs(Double(canvas.g) - srgb.greenComponent) < 1e-3
                    && abs(Double(canvas.b) - srgb.blueComponent) < 1e-3 && canvas.a == Float(srgb.alphaComponent), "\(color)")
        }
    }

    @Test func aPicturesColoursAreKeptInP3() throws {
        var scene = Scene(size: CGSize(width: 8, height: 8))
        scene.image("green", in: CGRect(x: 0, y: 0, width: 8, height: 8), cache: renderer.glyphs, scale: 1) {
            NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
                NSColor(displayP3Red: 0, green: 1, blue: 0, alpha: 1).setFill()
                rect.fill()
                return true
            }
        }
        let image = try #require(renderer.image(scene, size: CGSize(width: 8, height: 8), scale: 1))
        let p = pixel(image, 4, 4)
        #expect(p.g >= 254 && p.r <= 1 && p.b <= 1) // P3's own green, not clipped to sRGB's
    }
}

@MainActor
struct ResolvedColourTests {
    @Test func aColourIsResolvedOnceForEachAppearanceAndAgainWhenTheSystemsColoursChange() {
        let cache = ResolvedColors.shared, dark = NSAppearance(named: .darkAqua)!, light = NSAppearance(named: .aqua)!
        // A dynamic colour no other test resolves, one value in dark and another in light.
        let color = NSColor(name: NSColor.Name("resolved-\(UUID().uuidString)")) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.9, green: 0.2, blue: 0.1, alpha: 1)
                                                                        : NSColor(srgbRed: 0.1, green: 0.3, blue: 0.8, alpha: 1)
        }
        let before = cache.conversions
        let first = CanvasColor(color, in: dark)
        #expect(CanvasColor(color, in: dark) == first && cache.conversions == before + 1) // the second time kept
        let other = CanvasColor(color, in: light) // the other appearance: its own value
        #expect(other != first && cache.conversions == before + 2)
        #expect(other == CanvasColor.converted(color, in: light))
        // The system's colours (the accent among them) changed: resolved anew.
        NotificationCenter.default.post(name: NSColor.systemColorsDidChangeNotification, object: nil)
        #expect(CanvasColor(color, in: dark) == first && cache.conversions == before + 3)
        // The accent itself, as AppKit tells a change of it.
        let accent = CanvasColor(.controlAccentColor, in: dark), resolved = cache.conversions
        _ = CanvasColor(.controlAccentColor, in: dark)
        #expect(cache.conversions == resolved)
        NotificationCenter.default.post(name: NSColor.systemColorsDidChangeNotification, object: nil)
        #expect(CanvasColor(.controlAccentColor, in: dark) == accent && cache.conversions == resolved + 1)
    }
}

@MainActor
struct SymbolLayerTests {
    let renderer = CanvasRenderer()!

    /// The sum of a picture's alpha.
    func ink(_ image: CGImage) -> Int {
        let data = image.dataProvider!.data! as Data
        var total = 0
        for y in 0..<image.height { for x in 0..<image.width { total += Int(data[y * image.bytesPerRow + x * 4 + 3]) } }
        return total
    }

    /// AppKit's own draw of a symbol as a template, at 13 points, twice the scale: its ink.
    func appKitInk(_ name: String) -> Int {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))!
        let (width, height) = (Int(image.size.width * 2) + 2, Int(image.size.height * 2) + 2)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: 2, y: 2) // as a screen of twice the scale draws it
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0.5, y: 0.5, width: image.size.width, height: image.size.height))
        NSGraphicsContext.restoreGraphicsState()
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<(width * height)).reduce(0) { $0 + Int(pixels[$1 * 4 + 3]) }
    }

    /// A symbol is as wide and tall as SwiftUI draws it: an 11 point xmark 17×17 pixels of ink at 2×, a 7 point bold one
    /// 12×12 (drawn into a box twice its size, they were 19×17 and 12×10).
    @Test func aSymbolHasSwiftUIsShape() throws {
        func box(_ size: CGFloat, _ weight: NSFont.Weight) throws -> (Int, Int) {
            var scene = Scene(size: CGSize(width: 40, height: 40))
            scene.symbol("xmark", center: CGPoint(x: 20, y: 20), size: size, weight: weight, color: CanvasColor(r: 0, g: 0, b: 0),
                         cache: renderer.glyphs, scale: 2)
            let image = try #require(renderer.image(scene, size: CGSize(width: 40, height: 40), scale: 2))
            let data = image.dataProvider!.data! as Data
            var xs: [Int] = [], ys: [Int] = []
            for y in 0..<image.height { for x in 0..<image.width where data[y * image.bytesPerRow + x * 4 + 3] > 64 { xs.append(x); ys.append(y) } }
            return (xs.max()! - xs.min()! + 1, ys.max()! - ys.min()! + 1)
        }
        let eleven = try box(11, .regular), seven = try box(7, .bold)
        #expect(abs(eleven.0 - 17) <= 1 && abs(eleven.1 - 17) <= 1 && eleven.0 == eleven.1, "\(eleven)")
        #expect(abs(seven.0 - 12) <= 1 && abs(seven.1 - 12) <= 1 && seven.0 == seven.1, "\(seven)")
    }

    /// Monochrome, every layer is whole, as SwiftUI's `Image(systemName:)` draws one: pip.enter's back window had 0.8
    /// of the ink hierarchical; a symbol of one layer is the same either way.
    @Test func aMonochromeSymbolHasEveryLayerWhole() throws {
        func ink(_ name: String, monochrome: Bool) throws -> Int {
            var scene = Scene(size: CGSize(width: 40, height: 40))
            scene.symbol(name, center: CGPoint(x: 20, y: 20), size: 11, color: CanvasColor(r: 0, g: 0, b: 0), cache: renderer.glyphs, scale: 2,
                         monochrome: monochrome)
            return self.ink(try #require(renderer.image(scene, size: CGSize(width: 40, height: 40), scale: 2)))
        }
        #expect(Double(try ink("pip.enter", monochrome: true)) > 1.1 * Double(try ink("pip.enter", monochrome: false)))
        let one = (Double(try ink("xmark", monochrome: true)), Double(try ink("xmark", monochrome: false)))
        #expect(abs(one.0 / one.1 - 1) < 0.01, "\(one)")
    }

    /// A symbol that leans (its alignment rectangle narrower than its image) is centred by that rectangle, as SwiftUI
    /// centres it: arrow.clockwise half a point right of its image's middle, a pixel at 2×.
    @Test func aLeaningSymbolIsCentredByItsAlignmentRectangle() throws {
        let leaning = try #require(renderer.glyphs.symbol("arrow.clockwise", size: 11, weight: .regular, scale: 2))
        let even = try #require(renderer.glyphs.symbol("xmark", size: 11, weight: .regular, scale: 2))
        #expect(leaning.left == -leaning.width / 2 + 1 && even.left == -even.width / 2)
    }

    /// A symbol of several layers keeps its lighter layers lighter, as AppKit draws it: `laptopcomputer` in a palette of
    /// one colour had 1.8 times AppKit's ink. One of a single layer (`folder`) is as it was.
    @Test(arguments: ["laptopcomputer", "desktopcomputer", "folder"])
    func aSymbolHasAppKitsInk(_ name: String) throws {
        var scene = Scene(size: CGSize(width: 40, height: 40))
        scene.symbol(name, center: CGPoint(x: 20, y: 20), size: 13, color: CanvasColor(r: 0, g: 0, b: 0), cache: renderer.glyphs, scale: 2)
        let image = try #require(renderer.image(scene, size: CGSize(width: 40, height: 40), scale: 2))
        let ratio = Double(ink(image)) / Double(appKitInk(name))
        #expect(abs(ratio - 1) < 0.05, "\(name): \(ratio) of AppKit's ink")
    }
}

@MainActor
struct ProgressBarTests {
    let renderer = CanvasRenderer()!

    func picture(_ fraction: Double?, dark: Bool = true, time: CFTimeInterval = 0) throws -> (CGImage, Scene) {
        var scene = Scene(size: CGSize(width: 100, height: 10))
        let context = PaintContext(cache: renderer.glyphs, scale: 2, appearance: NSAppearance(named: dark ? .darkAqua : .aqua)!)
        ProgressBar.paint(in: CGRect(x: 0, y: 0, width: 100, height: 10), fraction: fraction, &scene, context, time: time)
        return (try #require(renderer.image(scene, size: CGSize(width: 100, height: 10), scale: 2)), scene)
    }

    func alpha(_ image: CGImage, _ x: Int, _ y: Int) -> Int {
        let data = image.dataProvider!.data! as Data
        return Int(data[y * image.bytesPerRow + x * 4 + 3])
    }

    /// Half done: the fill to the middle, the track beyond it, 6 points tall in the middle of its 10; nothing moves.
    @Test func aDeterminateBarFillsItsFractionAndDoesNotAnimate() throws {
        let (image, scene) = try picture(0.5)
        #expect(alpha(image, 50, 10) == 255 && alpha(image, 90, 10) == 255) // filled, at 25 and 45 points
        #expect(abs(alpha(image, 160, 10) - 20) <= 2) // the track beyond: white α 0.077
        #expect(alpha(image, 50, 3) == 0 && alpha(image, 50, 4) > 0) // 2 points of room above the 6
        #expect(!scene.animates)
        let (none, _) = try picture(0) // nothing done: a dot as wide as it is tall, not nothing
        #expect(alpha(none, 4, 10) == 255 && alpha(none, 16, 10) < 40)
    }

    /// On the glass, light: the fill black at about half strength, not the label's near-black.
    @Test func onTheGlassTheLightFillIsHalfStrength() throws {
        var scene = Scene(size: CGSize(width: 100, height: 10))
        let context = PaintContext(cache: renderer.glyphs, scale: 2, appearance: NSAppearance(named: .aqua)!)
        ProgressBar.paint(in: CGRect(x: 0, y: 0, width: 100, height: 10), fraction: 0.5, &scene, context, onGlass: true)
        let image = try #require(renderer.image(scene, size: CGSize(width: 100, height: 10), scale: 2))
        #expect(abs(alpha(image, 50, 10) - 139) <= 2, "\(alpha(image, 50, 10))") // α 0.525 over the track's 0.04: 114 on 240
    }

    /// Indeterminate: the segment as AppKit's mini bar runs it (filmed on a 300 point track), and the scene says it moves.
    @Test func anIndeterminateBarRunsAsAppKitsAndAsksForFrames() throws {
        func near(_ span: (CGFloat, CGFloat)?, _ from: CGFloat, _ to: CGFloat) -> Bool {
            span.map { abs($0.0 - from) < 12 && abs($0.1 - to) < 12 } ?? false
        }
        let at = { (t: CFTimeInterval) in ProgressBar.segment(at: t, width: 300) }
        #expect(near(at(0.06), 0, 65)) // out of the start: its front at 65, its back not yet moving
        #expect(near(at(0.287), 135.5, 236)) // across
        #expect(near(at(0.499), 274.5, 300)) // going out at the far end
        #expect(at(0.6) == nil) // gone
        #expect(near(at(0.9), 294, 300)) // a dot resting at the far end
        #expect(near(at(0.95 + 0.06), 235, 300)) // and back the other way
        let (_, scene) = try picture(nil, time: 0.3)
        #expect(scene.animates || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
}

@MainActor
struct OwnPictureTests {
    /// A picture, red above and blue below, 300 × 900 pixels.
    func make() -> CGImage? {
        let context = CGContext(data: nil, width: 300, height: 900, bitsPerComponent: 8, bytesPerRow: 1200, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 450)) // CG's y up: the bottom half
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 450, width: 300, height: 450))
        return context.makeImage()
    }

    /// Drawn from a texture of its own, scaled into its rectangle, upright, in its place among what is drawn before and
    /// after it; one texture for every size it is drawn at.
    @Test func aPictureOfItsOwnIsScaledUprightAndInOrder() throws {
        let renderer = try #require(CanvasRenderer())
        var made = 0
        func draw(height: CGFloat) throws -> CGImage {
            var scene = Scene(size: CGSize(width: 120, height: 320))
            scene.shape(CGRect(x: 0, y: 0, width: 120, height: 320), fill: CanvasColor(r: 0, g: 1, b: 0)) // under it
            scene.picture("tall", in: CGRect(x: 10, y: 10, width: 100, height: height), cache: renderer.glyphs) { made += 1; return make() }
            scene.shape(CGRect(x: 0, y: 0, width: 20, height: 20), fill: CanvasColor(r: 1, g: 1, b: 1)) // over it
            return try #require(renderer.image(scene, size: CGSize(width: 120, height: 320), scale: 2))
        }
        let image = try draw(height: 300)
        let data = image.dataProvider!.data! as Data
        func pixel(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            let at = y * image.bytesPerRow + x * 4
            return (Int(data[at + 2]), Int(data[at + 1]), Int(data[at]))
        }
        // Red above, blue below: upright (sRGB's red and blue in the canvas's Display P3).
        let (top, bottom) = (pixel(120, 100), pixel(120, 550))
        #expect(top.r > 200 && top.b < 80 && bottom.b > 200 && bottom.r < 80, "\(top) \(bottom)")
        #expect(pixel(230, 630) == (0, 255, 0)) // outside it: what was under it
        #expect(pixel(30, 30) == (255, 255, 255)) // what came after it is over it
        _ = try draw(height: 150) // another size: the same texture
        #expect(made == 1 && renderer.glyphs.picturesKept == 1)
    }
}
