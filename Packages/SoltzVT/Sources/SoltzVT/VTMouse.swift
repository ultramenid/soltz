// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GhosttyVt

/// A turn of the wheel is a button to a program, pressed once a row and never released.
public enum VTMouseButton: Sendable { case left, right, middle, wheelUp, wheelDown }

public enum VTMouseAction: Sendable { case press, release, motion }

extension VTTerminal {
    /// The program asked to be told of the mouse: clicks are its own then, and not the user's to select with.
    public var wantsMouse: Bool { reading(GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, false) }
}

/// What a program is told of the mouse: the library's mouse encoder, which writes a click, a move or a turn of the
/// wheel in the format the program chose (X10, UTF-8, SGR, URxvt, SGR by the pixel) and writes nothing of what the
/// program did not ask for. For the terminal's own thread.
public final class VTMouse {
    private let terminal: VTTerminal
    private let encoder: GhosttyMouseEncoder
    private var event: GhosttyMouseEvent?

    public init?(_ terminal: VTTerminal) {
        var made: GhosttyMouseEncoder?
        guard ghostty_mouse_encoder_new(nil, &made) == GHOSTTY_SUCCESS, let made else { return nil }
        (self.terminal, encoder) = (terminal, made)
        // From here a failure runs `deinit`, which frees what was made.
        guard ghostty_mouse_event_new(nil, &event) == GHOSTTY_SUCCESS else { return nil }
        // A move inside one cell is told once, as xterm tells it.
        var once = true
        ghostty_mouse_encoder_set(encoder, GHOSTTY_MOUSE_ENCODER_OPT_TRACK_LAST_CELL, &once)
    }

    deinit {
        ghostty_mouse_event_free(event)
        ghostty_mouse_encoder_free(encoder)
    }

    /// The bytes that tell the program of it. Nil for what the program did not ask to be told: all of it while
    /// `wantsMouse` is false, a move under the modes that tell clicks only, a second move in one cell.
    /// `button` on a move is the button held, nil for none.
    public func report(_ action: VTMouseAction, _ button: VTMouseButton?, at point: VTPoint, mods: VTMods = []) -> Data? {
        // The modes are the program's to change at any time: the encoder takes them, and the grid, for every event.
        ghostty_mouse_encoder_set_from_terminal(encoder, terminal.raw)
        let grid = terminal.grid
        var size = GhosttyMouseEncoderSize()
        size.size = MemoryLayout<GhosttyMouseEncoderSize>.size
        (size.screen_width, size.screen_height) = (UInt32(grid.columns * grid.cellWidth), UInt32(grid.rows * grid.cellHeight))
        (size.cell_width, size.cell_height) = (UInt32(grid.cellWidth), UInt32(grid.cellHeight))
        ghostty_mouse_encoder_set(encoder, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size)
        // A drag is told on past the surface's edge, a move with no button held is not.
        var held = action == .press || (action == .motion && button != nil)
        ghostty_mouse_encoder_set(encoder, GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED, &held)

        let done = switch action {
        case .press: GHOSTTY_MOUSE_ACTION_PRESS
        case .release: GHOSTTY_MOUSE_ACTION_RELEASE
        case .motion: GHOSTTY_MOUSE_ACTION_MOTION
        }
        ghostty_mouse_event_set_action(event, done)
        if let button {
            let which = switch button {
            case .left: GHOSTTY_MOUSE_BUTTON_LEFT
            case .right: GHOSTTY_MOUSE_BUTTON_RIGHT
            case .middle: GHOSTTY_MOUSE_BUTTON_MIDDLE
            case .wheelUp: GHOSTTY_MOUSE_BUTTON_FOUR
            case .wheelDown: GHOSTTY_MOUSE_BUTTON_FIVE
            }
            ghostty_mouse_event_set_button(event, which)
        } else {
            ghostty_mouse_event_clear_button(event)
        }
        ghostty_mouse_event_set_mods(event, mods.rawValue)
        // The encoder tells no press from outside its screen, which here is the grid. A press is always on the
        // surface, and the surface may be a part of a cell larger than the grid: such a press is the nearest cell's.
        var point = point
        if action == .press {
            point.x = min(max(0, point.x), Double(size.screen_width - 1))
            point.y = min(max(0, point.y), Double(size.screen_height - 1))
        }
        ghostty_mouse_event_set_position(event, GhosttyMousePosition(x: Float(point.x), y: Float(point.y)))

        // The longest report, SGR with five digits a number, is well under this.
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 128) { bytes in
            var count = 0
            guard ghostty_mouse_encoder_encode(encoder, event, bytes.baseAddress, bytes.count, &count) == GHOSTTY_SUCCESS,
                  count > 0 else { return nil }
            return Data(bytes.prefix(count))
        }
    }

    /// The wheel turned by whole rows over a point, up for fewer than none. Whose the wheel is decides what it does:
    /// - a program that asked for the mouse is told, a report a row; the bytes are returned, none where the mode it
    ///   chose tells no wheel;
    /// - in the alternate screen under alternate-scroll mode (1007) it is the arrow keys, a key a row: a pager has no
    ///   scrollback to show, and scrolls itself;
    /// - otherwise it is the user's: the viewport moves through the scrollback and nil is returned, for the caller
    ///   to draw again.
    public func wheel(rows: Int, at point: VTPoint, mods: VTMods = []) -> Data? {
        let count = Int(clamping: rows.magnitude)
        if terminal.wantsMouse {
            let one = report(.press, rows < 0 ? .wheelUp : .wheelDown, at: point, mods: mods) ?? Data()
            return Data(repeatElement(one, count: count).joined())
        }
        if terminal.isAlternateScreen, terminal.mode(1007) {
            // Mode 1 is the cursor keys': on, a program reads them in the application form.
            let key = (terminal.mode(1) ? "\u{1b}O" : "\u{1b}[") + (rows < 0 ? "A" : "B")
            return Data(String(repeating: key, count: count).utf8)
        }
        terminal.scroll(rows: rows)
        return nil
    }
}
