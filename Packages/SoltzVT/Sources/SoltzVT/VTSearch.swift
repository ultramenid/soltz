// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GhosttyVt

/// Find in a terminal: the library's own search, through the scrollback and the screen, from the newest line up. Every
/// call reads the terminal, and so does letting it go: all of it with the terminal held, as all else of the terminal is.
public final class VTSearch {
    private let raw: GhosttySearch
    private let terminal: VTTerminal

    public init?(_ terminal: VTTerminal) {
        var made: GhosttySearch?
        guard ghostty_search_new(nil, &made, terminal.raw) == GHOSTTY_SUCCESS, let made else { return nil }
        (raw, self.terminal) = (made, terminal)
    }

    deinit { ghostty_search_free(raw) }

    /// Looks for `text`, ASCII letters in either case, and finds every match there is now; "" looks for nothing.
    // shortcut: the whole scrollback is searched at once, on the caller's thread; for a scrollback that makes typing
    // in the find bar lag, tick and feed it a little at a time (`ghostty_search_tick`, `ghostty_search_feed`).
    public func look(for text: String) {
        let bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            var needle = GhosttyString(ptr: buffer.baseAddress, len: buffer.count)
            _ = ghostty_search_set(raw, GHOSTTY_SEARCH_OPT_NEEDLE, &needle)
        }
        ghostty_search_run(raw)
    }

    /// Goes to the next match up through the history (`older`) or back down, round at either end, with the viewport
    /// brought to it if it is out of view. The match is the terminal's selection: that is how it is seen, and copied.
    /// False, and nothing selected, when there is none.
    @discardableResult
    public func select(older: Bool) -> Bool {
        var match = GhosttySelection()
        guard (older ? ghostty_search_select_next(raw) : ghostty_search_select_prev(raw)) == GHOSTTY_SUCCESS,
              ghostty_search_get(raw, GHOSTTY_SEARCH_DATA_SELECTED_MATCH, &match) == GHOSTTY_SUCCESS else {
            terminal.clearSelection()
            return false
        }
        terminal.select(match)
        return true
    }

    /// Which match is selected, 1 the newest, nil for none; and how many there are.
    public var place: (current: Int?, total: Int) {
        var (total, index) = (0, 0)
        ghostty_search_get(raw, GHOSTTY_SEARCH_DATA_TOTAL_MATCHES, &total)
        let selected = ghostty_search_get(raw, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &index) == GHOSTTY_SUCCESS
        return (selected ? index + 1 : nil, total)
    }
}
