// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SwiftUI

extension Workspace {
    /// ⌘F: the find bar of the terminal with the keys, opened, or given the keys back.
    func showFind() {
        guard let session = activeSession, !session.showsFiles else { return }
        withAnimation(Theme.motion) { session.find = session.find ?? .init() }
        session.find?.asked += 1
    }

    func find(_ text: String, in session: TerminalSession) {
        guard text != session.find?.text else { return } // a field writes its text back as it takes the keys
        let place = session.terminal.find(text)
        session.find?.text = text
        session.find?.place = place
    }

    /// ⌘G and ⇧⌘G, while the active terminal's find bar is open.
    func findAgain(older: Bool, in session: TerminalSession? = nil) {
        guard let session = session ?? activeSession, session.find?.text.isEmpty == false else { return }
        session.find?.place = session.terminal.findAgain(older: older)
    }

    /// Closes the bar: the match stays selected and in view, and the terminal has the keys again.
    func endFind(_ session: TerminalSession) {
        withAnimation(Theme.motion) { session.find = nil }
        session.terminal.focus()
    }
}
