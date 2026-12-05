// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
@testable import Soltz
import SoltzCanvas
import Testing

@MainActor
struct ChangesCanvasTests {
    /// A changed word's mark is its appearance's red or green: one made in dark is not light's after a switch.
    @Test func aChangedWordsMarkIsItsAppearancesColour() {
        let dark = NSAppearance(named: .darkAqua)!, light = NSAppearance(named: .aqua)!
        for (mark, base) in [(ChangesCanvas.Coordinator.oldWord, NSColor.systemRed), (ChangesCanvas.Coordinator.newWord, .systemGreen)] {
            // Asked in dark first, as a window in dark mode makes it, then in light.
            let inDark = CanvasColor(mark, in: dark), inLight = CanvasColor(mark, in: light)
            #expect(inDark != inLight)
            #expect(inDark == CanvasColor(base.resolved(in: dark).withAlphaComponent(0.35), in: dark))
            #expect(inLight == CanvasColor(base.resolved(in: light).withAlphaComponent(0.35), in: light))
            #expect(inDark.a == 0.35 && inLight.a == 0.35)
        }
    }
}

private extension NSColor {
    func resolved(in appearance: NSAppearance) -> NSColor {
        var made = self
        appearance.performAsCurrentDrawingAppearance { made = usingColorSpace(.displayP3) ?? self }
        return made
    }
}
