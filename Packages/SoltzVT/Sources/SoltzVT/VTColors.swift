// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GhosttyVt

/// The colours a terminal starts from: what a palette of the app's gives it. A program may still change any of them
/// for itself (OSC 4, 10, 11, 12) and gets these back when it resets them.
public extension VTTerminal {
    /// The colour of text that names none. Nil leaves the terminal without one of its own.
    func setForeground(_ color: VTColor?) { set(GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, color) }

    /// The colour behind text that names none: what inverse text is drawn in, and what a program that asks is told.
    func setBackground(_ color: VTColor?) { set(GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, color) }

    /// Nil is a cursor in the foreground's colour.
    func setCursorColor(_ color: VTColor?) { set(GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, color) }

    /// The palette from colour 0 up: sixteen for the named colours, 256 for all of it. The colours after those given
    /// are the library's own, and so is all of it for none.
    func setPalette(_ colors: [VTColor]) {
        ghostty_terminal_set(raw, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, nil)
        guard !colors.isEmpty else { return }
        var palette = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: 256)
        guard ghostty_terminal_get(raw, GHOSTTY_TERMINAL_DATA_COLOR_PALETTE_DEFAULT, &palette) == GHOSTTY_SUCCESS else { return }
        for (place, color) in colors.prefix(256).enumerated() { palette[place] = GhosttyColorRgb(r: color.red, g: color.green, b: color.blue) }
        ghostty_terminal_set(raw, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, palette)
    }

    private func set(_ option: GhosttyTerminalOption, _ color: VTColor?) {
        guard let color else { return _ = ghostty_terminal_set(raw, option, nil) }
        var rgb = GhosttyColorRgb(r: color.red, g: color.green, b: color.blue)
        ghostty_terminal_set(raw, option, &rgb)
    }
}
