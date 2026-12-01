// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GhosttyVt

/// What XTVERSION answers, as the shipped engine does: "ghostty" and the version of the source both are built from.
/// Kept for as long as the process runs: the library reads it after the callback that hands it over has returned.
private nonisolated(unsafe) let version = strdup("ghostty " + String(cString: ghostty_version()))!

private func string(_ bytes: GhosttyString) -> String {
    String(decoding: UnsafeBufferPointer(start: bytes.ptr, count: bytes.len), as: UTF8.self)
}

/// The terminal a callback is for: what `init` gave the library as its userdata.
private func owner(_ me: UnsafeMutableRawPointer?) -> VTTerminal? {
    me.map { Unmanaged<VTTerminal>.fromOpaque($0).takeUnretainedValue() }
}

extension VTTerminal {
    /// The program has begun a frame it has not finished (synchronized output, mode 2026): the screen is not to be
    /// drawn while this is true. A resize ends it, and a reset. A program that dies inside its frame leaves it true,
    /// so the view gives up waiting after a second, as Ghostty does.
    public var isSynchronized: Bool { mode(2026) }

    /// The program has the alternate screen (an editor, a pager): it has no scrollback of its own.
    public var isAlternateScreen: Bool {
        var screen = GHOSTTY_TERMINAL_SCREEN_PRIMARY
        return ghostty_terminal_get(raw, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen) == GHOSTTY_SUCCESS
            && screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE
    }

    /// Ends a program's frame for it (mode 2026 off): for one that began a frame and never finished it.
    public func endSynchronized() {
        var off = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2026, false), value: false)
        ghostty_terminal_set(raw, GHOSTTY_TERMINAL_OPT_MODE, &off)
    }

    /// Whether a mode is on, by its number: a DEC private mode (`CSI ? n h`) unless `ansi`. False for one the
    /// library does not know.
    public func mode(_ number: UInt16, ansi: Bool = false) -> Bool {
        var asked = GhosttyTerminalModeConfig(mode: ghostty_mode_new(number, ansi), value: false)
        return ghostty_terminal_get(raw, GHOSTTY_TERMINAL_DATA_MODE, &asked) == GHOSTTY_SUCCESS && asked.value
    }

    /// Tells a program that asked to be told (mode 2031) that light became dark, or dark light.
    func reportScheme() {
        guard mode(2031) else { return }
        var bytes = [UInt8](repeating: 0, count: 16), count = 0
        let scheme = isDark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
        guard ghostty_color_scheme_report_encode(scheme, &bytes, bytes.count, &count) == GHOSTTY_SUCCESS else { return }
        onReply?(Data(bytes.prefix(count)))
    }

    /// Asks the library for everything it reports and answers through its owner. Once, from `init`.
    func listen() {
        typealias Told = @convention(c) (GhosttyTerminal?, UnsafeMutableRawPointer?) -> Void
        let bell: Told = { _, me in owner(me)?.onBell?() }
        // These two say only that it changed: the terminal has the new value.
        let title: Told = { _, me in owner(me).map { $0.onTitleChange?($0.kept(GHOSTTY_TERMINAL_DATA_TITLE)) } }
        let folder: Told = { _, me in owner(me).map { $0.onWorkingDirectoryChange?($0.kept(GHOSTTY_TERMINAL_DATA_PWD)) } }
        let notice: @convention(c) (GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafePointer<GhosttyTerminalDesktopNotification>?) -> Void = { _, me, said in
            guard let said = said?.pointee else { return }
            owner(me)?.onNotification?(string(said.title), string(said.body))
        }
        // Text for the Mac's own clipboard only: the selection clipboards of other systems are none of it, a request
        // to empty it is not passed on, and a request to read it has no callback at all, which is the refusal.
        // shortcut: the request is left unanswered, so a program that waits for an answer (kitty's OSC 5522; OSC 52
        // has none) hears "denied" whatever the owner then decides; answer it once the owner can decide at once.
        let copy: @convention(c) (GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafePointer<GhosttyClipboardWrite>?) -> Void = { _, me, asked in
            guard let asked = asked?.pointee, asked.location == GHOSTTY_CLIPBOARD_LOCATION_STANDARD,
                  let text = UnsafeBufferPointer(start: asked.contents, count: asked.contents_len)
                  .first(where: { string($0.mime).hasPrefix("text/plain") })
            else { return }
            owner(me)?.onClipboardWrite?(string(text.data))
        }
        let scheme: @convention(c) (GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafeMutablePointer<GhosttyColorScheme>?) -> Bool = { _, me, out in
            guard let me = owner(me), let out else { return false }
            out.pointee = me.isDark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
            return true
        }
        // What the shipped engine says it is (`deviceAttributes` in Ghostty's stream_handler.zig): a VT220 with
        // colour and a clipboard a program can set, firmware 10.
        let attributes: @convention(c) (GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafeMutablePointer<GhosttyDeviceAttributes>?) -> Bool = { _, _, out in
            guard let out else { return false }
            out.pointee.primary.conformance_level = UInt16(GHOSTTY_DA_CONFORMANCE_VT220)
            out.pointee.primary.features.0 = UInt16(GHOSTTY_DA_FEATURE_ANSI_COLOR)
            out.pointee.primary.features.1 = UInt16(GHOSTTY_DA_FEATURE_CLIPBOARD)
            out.pointee.primary.num_features = 2
            out.pointee.secondary.device_type = UInt16(GHOSTTY_DA_DEVICE_TYPE_VT220)
            out.pointee.secondary.firmware_version = 10
            return true
        }
        // The terminal keeps its size in pixels whole (`resize`): a cell's is that over the grid's.
        let size: @convention(c) (GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafeMutablePointer<GhosttySizeReportSize>?) -> Bool = { terminal, _, out in
            guard let out else { return false }
            var width: UInt32 = 0, height: UInt32 = 0
            guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLS, &out.pointee.columns) == GHOSTTY_SUCCESS,
                  ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ROWS, &out.pointee.rows) == GHOSTTY_SUCCESS,
                  ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_WIDTH_PX, &width) == GHOSTTY_SUCCESS,
                  ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_HEIGHT_PX, &height) == GHOSTTY_SUCCESS,
                  out.pointee.columns > 0, out.pointee.rows > 0
            else { return false }
            out.pointee.cell_width = width / UInt32(out.pointee.columns)
            out.pointee.cell_height = height / UInt32(out.pointee.rows)
            return true
        }
        let named: @convention(c) (GhosttyTerminal?, UnsafeMutableRawPointer?) -> GhosttyString = { _, _ in
            version.withMemoryRebound(to: UInt8.self, capacity: 1) { GhosttyString(ptr: $0, len: strlen(version)) }
        }
        for (option, callback) in [
            (GHOSTTY_TERMINAL_OPT_BELL, unsafeBitCast(bell, to: UnsafeRawPointer.self)),
            (GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, unsafeBitCast(title, to: UnsafeRawPointer.self)),
            (GHOSTTY_TERMINAL_OPT_PWD_CHANGED, unsafeBitCast(folder, to: UnsafeRawPointer.self)),
            (GHOSTTY_TERMINAL_OPT_DESKTOP_NOTIFICATION, unsafeBitCast(notice, to: UnsafeRawPointer.self)),
            (GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE, unsafeBitCast(copy, to: UnsafeRawPointer.self)),
            (GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, unsafeBitCast(scheme, to: UnsafeRawPointer.self)),
            (GHOSTTY_TERMINAL_OPT_DEVICE_ATTRIBUTES, unsafeBitCast(attributes, to: UnsafeRawPointer.self)),
            (GHOSTTY_TERMINAL_OPT_SIZE, unsafeBitCast(size, to: UnsafeRawPointer.self)),
            (GHOSTTY_TERMINAL_OPT_XTVERSION, unsafeBitCast(named, to: UnsafeRawPointer.self)),
        ] {
            ghostty_terminal_set(raw, option, callback)
        }
    }

    /// A text the terminal keeps (its title, its folder), copied: the library's own is gone with the next write.
    private func kept(_ what: GhosttyTerminalData) -> String {
        var bytes = GhosttyString()
        return ghostty_terminal_get(raw, what, &bytes) == GHOSTTY_SUCCESS ? string(bytes) : ""
    }
}
