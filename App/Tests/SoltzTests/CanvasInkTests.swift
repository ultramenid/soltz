// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import Testing
@testable import Soltz

/// The colours the canvas draws for SwiftUI's on the glass (`CanvasInk.onGlass`): the measured ones for the system
/// colours vibrancy changed, the colour itself for any other, its alpha kept.
@MainActor
struct CanvasInkTests {
    /// A P3 colour from 0…255 channels, as the table writes them.
    func p3(_ r: Float, _ g: Float, _ b: Float, _ a: Float = 1) -> CanvasColor { CanvasColor(r: r / 255, g: g / 255, b: b / 255, a: a) }

    func near(_ a: CanvasColor, _ b: CanvasColor) -> Bool {
        abs(a.r - b.r) < 0.002 && abs(a.g - b.g) < 0.002 && abs(a.b - b.b) < 0.002 && abs(a.a - b.a) < 0.002
    }

    @Test func theSystemColoursTheGlassChangedAreDrawnAsMeasured() {
        #expect(near(CanvasInk.onGlass(.systemGreen, dark: true), p3(93, 253, 132)))
        #expect(near(CanvasInk.onGlass(.systemGreen, dark: false), p3(33, 185, 72)))
        #expect(near(CanvasInk.onGlass(.systemOrange, dark: true), p3(255, 186, 80)))
        #expect(near(CanvasInk.onGlass(.systemOrange, dark: false), p3(238, 128, 32)))
        #expect(near(CanvasInk.onGlass(.systemRed, dark: true), p3(255, 99, 99)))
        #expect(near(CanvasInk.askingOrange(dark: true), p3(255, 186, 80)))
    }

    @Test func anyOtherColourAndARedNotMeasuredInLightAreThemselves() {
        for dark in [true, false] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            for color in [NSColor.controlAccentColor, .systemBlue, .labelColor, NSColor(srgbRed: 0.63, green: 0.76, blue: 0.51, alpha: 1)] {
                #expect(near(CanvasInk.onGlass(color, dark: dark), CanvasColor(color, in: appearance)))
            }
        }
        #expect(near(CanvasInk.onGlass(.systemRed, dark: false), CanvasColor(.systemRed, in: NSAppearance(named: .aqua)!)))
    }

    /// A colour with an alpha of its own: the substitute with that alpha. (`.systemGreen.withAlphaComponent` is no such colour:
    /// AppKit resolves the dynamic colour in the appearance current as it is called, and freezes it. Give `.opacity` to
    /// what `onGlass` returns instead.)
    @Test func aColoursAlphaIsKept() {
        let green = CanvasColor(.systemGreen, in: NSAppearance(named: .darkAqua)!)
        let faint = NSColor(displayP3Red: CGFloat(green.r), green: CGFloat(green.g), blue: CGFloat(green.b), alpha: 0.4)
        #expect(near(CanvasInk.onGlass(faint, dark: true), p3(93, 253, 132, 0.4)))
        let tint = NSColor.controlAccentColor.withAlphaComponent(0.15)
        #expect(near(CanvasInk.onGlass(tint, dark: false), CanvasColor(tint, in: NSAppearance(named: .aqua)!)))
    }
}
