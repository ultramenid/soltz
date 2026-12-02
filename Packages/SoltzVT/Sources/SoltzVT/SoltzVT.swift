// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GhosttyVt

/// A terminal's state and nothing that draws it: Ghostty's `libghostty-vt`, which parses what a program writes and
/// keeps the screen, the scrollback, the cursor and the modes. A renderer of the app's own reads it; this is what
/// that renderer will stand on. Not safe to use from two threads at once: its owner keeps it to one.
///
/// What it tells its owner, the closures below, it tells during `write`, on the thread that called it, in the order
/// the program wrote: the terminal is in the middle of the sequence that told. So none of them may call `write`, and
/// one that has work for another thread hands it over and returns.
public final class VTTerminal {
    let raw: GhosttyTerminal
    /// What the terminal answers a program that asks it something (where the cursor is, what it can do): bytes for
    /// the program, handed over during `write`, on its thread. Never to call `write` from: the terminal is in the
    /// middle of the sequence that asked. `isDark` tells a program here too, when it is set.
    public var onReply: ((Data) -> Void)?
    /// The title the program gives its window (OSC 0, OSC 2), each time it sets one, the same one too.
    public var onTitleChange: ((String) -> Void)?
    /// The folder the program says it is in, as it wrote it: a shell's OSC 7 is `file://host/path`, percent-encoded
    /// and of whatever host the shell is on, where OSC 9;9 and OSC 1337 give a bare path. Empty when it takes it back.
    public var onWorkingDirectoryChange: ((String) -> Void)?
    /// The bell (BEL).
    public var onBell: (() -> Void)?
    /// A notification the program wants shown (OSC 9, OSC 777), its title and its text. OSC 9 has no title: empty.
    public var onNotification: ((_ title: String, _ body: String) -> Void)?
    /// Text the program wants on the clipboard (OSC 52), decoded. Whether it gets there is the owner's to decide:
    /// nothing is written here. A program that asks to read the clipboard is never answered.
    public var onClipboardWrite: ((String) -> Void)?
    /// Whether the app is dark: what a program that asks is told (`CSI ? 996 n`), and one that asked to follow it
    /// (mode 2031) is told when it changes, through `onReply`.
    public var isDark = false {
        didSet { if isDark != oldValue { reportScheme() } }
    }

    /// Nil when the library cannot make a terminal of that size.
    public init?(columns: UInt16, rows: UInt16) {
        _ = pngDecoder // the process's, before the first terminal uses the library
        var made: GhosttyTerminal?
        guard ghostty_terminal_new(nil, &made, columns, rows) == GHOSTTY_SUCCESS, let made else { return nil }
        raw = made
        // The library calls back with what it was given here: this terminal, unretained, as it lives no longer than it.
        let reply: @convention(c) (GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafePointer<UInt8>?, Int) -> Void = { _, me, bytes, count in
            guard let me, let bytes else { return }
            Unmanaged<VTTerminal>.fromOpaque(me).takeUnretainedValue().onReply?(Data(bytes: bytes, count: count))
        }
        ghostty_terminal_set(raw, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(self).toOpaque())
        ghostty_terminal_set(raw, GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(reply, to: UnsafeRawPointer.self))
        // What scrolled off is kept up to Ghostty's own `scrollback-limit-bytes`, which the shipped engine is left
        // at. The library's is one page, some hundreds of lines.
        var kept = 50_000_000
        ghostty_terminal_set(raw, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &kept)
        keepImages()
        // As in the shipped engine, from the start and after a reset: a grapheme is one cell's (mode 2027; without it a
        // flag is two letters and a skin tone a square beside its emoji), and the cursor blinks until a program says
        // otherwise (Ghostty's `cursor-style-blink` left alone).
        var clusters = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2027, false), value: true)
        ghostty_terminal_set(raw, GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, &clusters)
        var blinks = true
        ghostty_terminal_set(raw, GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_BLINK, &blinks)
        listen()
    }

    deinit { ghostty_terminal_free(raw) }

    /// Output from the program in the terminal, escape sequences and all.
    public func write(_ bytes: Data) {
        bytes.withUnsafeBytes { ghostty_terminal_vt_write(raw, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
    }

    /// False when the library refuses the size; the terminal keeps the one it had.
    @discardableResult
    public func resize(columns: UInt16, rows: UInt16, cellWidth: UInt32, cellHeight: UInt32) -> Bool {
        ghostty_terminal_resize(raw, columns, rows, cellWidth, cellHeight) == GHOSTTY_SUCCESS
    }

    /// The screen as plain text, rows without their trailing blanks and a line the screen wrapped in one piece.
    /// Nil when the library cannot format it.
    public func text() -> String? {
        var made: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &made, raw) == GHOSTTY_SUCCESS, let formatter = made else { return nil }
        defer { ghostty_formatter_free(formatter) }
        var unwrap = true // plain text and trimmed rows are the formatter's own defaults
        guard ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap) == GHOSTTY_SUCCESS else { return nil }
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_formatter_format_alloc(formatter, nil, &bytes, &count) == GHOSTTY_SUCCESS else { return nil }
        guard let bytes else { return "" } // a screen with nothing on it
        defer { ghostty_free(nil, bytes, count) }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }
}
