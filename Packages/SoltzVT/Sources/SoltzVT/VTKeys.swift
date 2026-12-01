// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GhosttyVt

/// The modifier keys held with a key, in the library's own bits (`GHOSTTY_MODS_…`).
public struct VTMods: OptionSet, Sendable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    public static let shift = VTMods(rawValue: UInt16(GHOSTTY_MODS_SHIFT))
    public static let control = VTMods(rawValue: UInt16(GHOSTTY_MODS_CTRL))
    public static let alt = VTMods(rawValue: UInt16(GHOSTTY_MODS_ALT))
    public static let command = VTMods(rawValue: UInt16(GHOSTTY_MODS_SUPER))
    public static let capsLock = VTMods(rawValue: UInt16(GHOSTTY_MODS_CAPS_LOCK))
}

/// A key pressed, held or let go, with what the keyboard layout made of it.
public struct VTKeyEvent: Sendable {
    public enum Action: Sendable { case press, release, `repeat` }

    /// The Mac's virtual key code, as `NSEvent.keyCode` has it: the key's place, whatever the layout prints on it.
    /// Nil for text no one key typed, as an input method commits.
    public var keyCode: UInt16?
    public var action: Action
    public var mods: VTMods
    /// The modifiers the layout used up making `text`: Shift in "A"; never Control or Command.
    public var consumed: VTMods
    /// What the key types in the layout, before Control's doing: "c" for Control-C. Never a control character or
    /// AppKit's private one for a function key: such a key has no text, and the encoder goes by `keyCode`.
    public var text: String
    /// The key's character with no modifier held; 0 when it has none.
    public var unshifted: UInt32
    /// An input method is putting text together with this key: it is not the program's.
    public var composing: Bool

    public init(keyCode: UInt16?, action: Action = .press, mods: VTMods = [], consumed: VTMods = [], text: String = "",
                unshifted: UInt32 = 0, composing: Bool = false) {
        (self.keyCode, self.action, self.mods, self.consumed) = (keyCode, action, mods, consumed)
        (self.text, self.unshifted, self.composing) = (text, unshifted, composing)
    }
}

/// Turns a key into the bytes a program expects of it, which depend on what the program asked of the terminal:
/// application cursor keys, the keypad, the kitty keyboard protocol, modifyOtherKeys, Alt as an escape before the key.
public final class VTKeyEncoder {
    private let raw: GhosttyKeyEncoder
    private let event: GhosttyKeyEvent

    /// Nil when the library cannot make one.
    public init?() {
        var encoder: GhosttyKeyEncoder?
        var event: GhosttyKeyEvent?
        guard ghostty_key_encoder_new(nil, &encoder) == GHOSTTY_SUCCESS, let encoder else { return nil }
        guard ghostty_key_event_new(nil, &event) == GHOSTTY_SUCCESS, let event else {
            ghostty_key_encoder_free(encoder)
            return nil
        }
        (raw, self.event) = (encoder, event)
    }

    deinit {
        ghostty_key_event_free(event)
        ghostty_key_encoder_free(raw)
    }

    /// The bytes of a key for the program in `terminal`, by its modes now. Empty when the key is nothing to the
    /// program: a modifier alone, a release it did not ask to hear of, a key an input method has.
    /// `optionAsAlt`: Option is the terminal's Alt for this key, not the layout's key for more characters.
    public func encode(_ key: VTKeyEvent, for terminal: VTTerminal, optionAsAlt: Bool = false) -> Data {
        ghostty_key_encoder_set_from_terminal(raw, terminal.raw)
        // The terminal knows nothing of Option: taking its modes puts this back to false every time.
        var option = optionAsAlt ? GHOSTTY_OPTION_AS_ALT_TRUE : GHOSTTY_OPTION_AS_ALT_FALSE
        ghostty_key_encoder_set(raw, GHOSTTY_KEY_ENCODER_OPT_MACOS_OPTION_AS_ALT, &option)

        let action = switch key.action {
        case .press: GHOSTTY_KEY_ACTION_PRESS
        case .release: GHOSTTY_KEY_ACTION_RELEASE
        case .repeat: GHOSTTY_KEY_ACTION_REPEAT
        }
        ghostty_key_event_set_action(event, action)
        ghostty_key_event_set_key(event, key.keyCode.flatMap { macKeys[$0] } ?? GHOSTTY_KEY_UNIDENTIFIED)
        ghostty_key_event_set_mods(event, key.mods.rawValue)
        ghostty_key_event_set_consumed_mods(event, key.consumed.rawValue)
        ghostty_key_event_set_unshifted_codepoint(event, key.unshifted)
        ghostty_key_event_set_composing(event, key.composing)

        var text = key.text
        return text.withUTF8 { utf8 in
            // The event keeps the pointer and not the bytes, so it is given them back before they go.
            ghostty_key_event_set_utf8(event, GhosttyString(ptr: utf8.baseAddress, len: utf8.count))
            defer { ghostty_key_event_set_utf8(event, GhosttyString(ptr: nil, len: 0)) }
            return filled(128) { ghostty_key_encoder_encode(raw, event, $0, $1, $2) }
        }
    }
}

extension VTTerminal {
    /// What pasting `text` sends the program: between the bracketed-paste marks when it asked for them (mode 2004),
    /// with each line end as Return otherwise. Either way a control character that could end the paste early, or be
    /// taken for a key, goes as a blank.
    public func paste(_ text: String) -> Data {
        var bytes = Array(text.utf8CString.dropLast()) // the library writes over what it is given
        let (count, bracketed) = (bytes.count, mode(2004))
        return filled(count + 12) { ghostty_paste_encode(&bytes, count, bracketed, $0, $1, $2) }
    }

    /// False when pasting `text` could run something at once: it has a line end, and the program has not asked for
    /// bracketed paste, in which a line end is only text. Ghostty's rule, which the shipped engine asks the user by.
    public func pasteIsSafe(_ text: String) -> Bool {
        mode(2004) || ghostty_paste_is_safe(text, text.utf8.count)
    }

    /// The report of the keys coming to the terminal or leaving it, for a program that asked to be told (mode 1004);
    /// nil for one that did not.
    public func focusReport(_ focused: Bool) -> Data? {
        guard mode(1004) else { return nil }
        return filled(8) { ghostty_focus_encode(focused ? GHOSTTY_FOCUS_GAINED : GHOSTTY_FOCUS_LOST, $0, $1, $2) }
    }

    /// The cell the cursor is in, row 0 the top line: where what belongs at the cursor is shown (an input method's
    /// candidates).
    public var cursorCell: (column: Int, row: Int) {
        var column: UInt16 = 0, row: UInt16 = 0
        ghostty_terminal_get(raw, GHOSTTY_TERMINAL_DATA_CURSOR_X, &column)
        ghostty_terminal_get(raw, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &row)
        return (Int(column), Int(row))
    }
}

/// What one of the library's encoders writes. They share a shape: a buffer, its size, and how much was written, or
/// how much room it wants when the buffer was too small. `guess` is a size that nearly always does.
private func filled(_ guess: Int, _ encode: (UnsafeMutablePointer<UInt8>?, Int, UnsafeMutablePointer<Int>?) -> GhosttyResult) -> Data {
    var bytes = [UInt8](repeating: 0, count: guess)
    var count = 0
    var result = encode(&bytes, bytes.count, &count)
    if result == GHOSTTY_OUT_OF_SPACE {
        bytes = [UInt8](repeating: 0, count: count)
        result = encode(&bytes, bytes.count, &count)
    }
    return result == GHOSTTY_SUCCESS ? Data(bytes.prefix(count)) : Data()
}

/// The library's key for each of the Mac's virtual key codes: Ghostty's own table (`src/input/keycodes.zig`, from
/// Chromium's), which the library leaves to whoever has the native event.
private let macKeys: [UInt16: GhosttyKey] = [
    0: GHOSTTY_KEY_A, 1: GHOSTTY_KEY_S, 2: GHOSTTY_KEY_D, 3: GHOSTTY_KEY_F, 4: GHOSTTY_KEY_H, 5: GHOSTTY_KEY_G,
    6: GHOSTTY_KEY_Z, 7: GHOSTTY_KEY_X, 8: GHOSTTY_KEY_C, 9: GHOSTTY_KEY_V, 10: GHOSTTY_KEY_INTL_BACKSLASH,
    11: GHOSTTY_KEY_B, 12: GHOSTTY_KEY_Q, 13: GHOSTTY_KEY_W, 14: GHOSTTY_KEY_E, 15: GHOSTTY_KEY_R, 16: GHOSTTY_KEY_Y,
    17: GHOSTTY_KEY_T, 18: GHOSTTY_KEY_DIGIT_1, 19: GHOSTTY_KEY_DIGIT_2, 20: GHOSTTY_KEY_DIGIT_3,
    21: GHOSTTY_KEY_DIGIT_4, 22: GHOSTTY_KEY_DIGIT_6, 23: GHOSTTY_KEY_DIGIT_5, 24: GHOSTTY_KEY_EQUAL,
    25: GHOSTTY_KEY_DIGIT_9, 26: GHOSTTY_KEY_DIGIT_7, 27: GHOSTTY_KEY_MINUS, 28: GHOSTTY_KEY_DIGIT_8,
    29: GHOSTTY_KEY_DIGIT_0, 30: GHOSTTY_KEY_BRACKET_RIGHT, 31: GHOSTTY_KEY_O, 32: GHOSTTY_KEY_U,
    33: GHOSTTY_KEY_BRACKET_LEFT, 34: GHOSTTY_KEY_I, 35: GHOSTTY_KEY_P, 36: GHOSTTY_KEY_ENTER, 37: GHOSTTY_KEY_L,
    38: GHOSTTY_KEY_J, 39: GHOSTTY_KEY_QUOTE, 40: GHOSTTY_KEY_K, 41: GHOSTTY_KEY_SEMICOLON, 42: GHOSTTY_KEY_BACKSLASH,
    43: GHOSTTY_KEY_COMMA, 44: GHOSTTY_KEY_SLASH, 45: GHOSTTY_KEY_N, 46: GHOSTTY_KEY_M, 47: GHOSTTY_KEY_PERIOD,
    48: GHOSTTY_KEY_TAB, 49: GHOSTTY_KEY_SPACE, 50: GHOSTTY_KEY_BACKQUOTE, 51: GHOSTTY_KEY_BACKSPACE,
    53: GHOSTTY_KEY_ESCAPE, 54: GHOSTTY_KEY_META_RIGHT, 55: GHOSTTY_KEY_META_LEFT, 56: GHOSTTY_KEY_SHIFT_LEFT,
    57: GHOSTTY_KEY_CAPS_LOCK, 58: GHOSTTY_KEY_ALT_LEFT, 59: GHOSTTY_KEY_CONTROL_LEFT, 60: GHOSTTY_KEY_SHIFT_RIGHT,
    61: GHOSTTY_KEY_ALT_RIGHT, 62: GHOSTTY_KEY_CONTROL_RIGHT, 64: GHOSTTY_KEY_F17, 65: GHOSTTY_KEY_NUMPAD_DECIMAL,
    67: GHOSTTY_KEY_NUMPAD_MULTIPLY, 69: GHOSTTY_KEY_NUMPAD_ADD, 71: GHOSTTY_KEY_NUM_LOCK,
    75: GHOSTTY_KEY_NUMPAD_DIVIDE, 76: GHOSTTY_KEY_NUMPAD_ENTER, 78: GHOSTTY_KEY_NUMPAD_SUBTRACT, 79: GHOSTTY_KEY_F18,
    80: GHOSTTY_KEY_F19, 81: GHOSTTY_KEY_NUMPAD_EQUAL, 82: GHOSTTY_KEY_NUMPAD_0, 83: GHOSTTY_KEY_NUMPAD_1,
    84: GHOSTTY_KEY_NUMPAD_2, 85: GHOSTTY_KEY_NUMPAD_3, 86: GHOSTTY_KEY_NUMPAD_4, 87: GHOSTTY_KEY_NUMPAD_5,
    88: GHOSTTY_KEY_NUMPAD_6, 89: GHOSTTY_KEY_NUMPAD_7, 90: GHOSTTY_KEY_F20, 91: GHOSTTY_KEY_NUMPAD_8,
    92: GHOSTTY_KEY_NUMPAD_9, 93: GHOSTTY_KEY_INTL_YEN, 94: GHOSTTY_KEY_INTL_RO, 95: GHOSTTY_KEY_NUMPAD_COMMA,
    96: GHOSTTY_KEY_F5, 97: GHOSTTY_KEY_F6, 98: GHOSTTY_KEY_F7, 99: GHOSTTY_KEY_F3, 100: GHOSTTY_KEY_F8,
    101: GHOSTTY_KEY_F9, 103: GHOSTTY_KEY_F11, 105: GHOSTTY_KEY_F13, 106: GHOSTTY_KEY_F16, 107: GHOSTTY_KEY_F14,
    109: GHOSTTY_KEY_F10, 110: GHOSTTY_KEY_CONTEXT_MENU, 111: GHOSTTY_KEY_F12, 113: GHOSTTY_KEY_F15,
    114: GHOSTTY_KEY_INSERT, 115: GHOSTTY_KEY_HOME, 116: GHOSTTY_KEY_PAGE_UP, 117: GHOSTTY_KEY_DELETE,
    118: GHOSTTY_KEY_F4, 119: GHOSTTY_KEY_END, 120: GHOSTTY_KEY_F2, 121: GHOSTTY_KEY_PAGE_DOWN, 122: GHOSTTY_KEY_F1,
    123: GHOSTTY_KEY_ARROW_LEFT, 124: GHOSTTY_KEY_ARROW_RIGHT, 125: GHOSTTY_KEY_ARROW_DOWN, 126: GHOSTTY_KEY_ARROW_UP,
]
