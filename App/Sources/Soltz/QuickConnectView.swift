// SPDX-License-Identifier: AGPL-3.0-only
import SoltzCore
import SoltzHostsUI
import SwiftUI
import UniformTypeIdentifiers

/// The words for an `ssh-step` a connection reports (the login card, a pane's header and its tab while connecting).
enum QuickConnectView {
    static func label(for step: String?) -> String {
        switch step {
        case "knocking": "Knocking…"
        case "tcp_connected": "Connected"
        case "handshake": "Checking host key…"
        case "authenticating": "Authenticating…"
        case "opening_shell": "Opening shell…"
        default: "Connecting…"
        }
    }
}

extension View {
    /// Asks about the host key `session` reports while connecting: one seen for the first time, or one that differs
    /// from the key trusted before. Cancel is the default button, so Return never trusts a key, and the user is shown
    /// what to compare: the host and port, the new fingerprint, and the trusted one when there is one.
    func hostKeyAlert(_ session: TerminalSession?, host: String, core: Core) -> some View {
        let conflict = session?.conflict
        let first = conflict?.isFirstSight == true
        let name = conflict.map { "\($0.host ?? host):\($0.port ?? 22)" } ?? host
        return alert(first ? "Trust This Host?" : "Host Key Changed", isPresented: .constant(conflict != nil)) {
            Button("Cancel", role: .cancel) { session?.answer(.abort, via: core) }.keyboardShortcut(.defaultAction)
            if first {
                Button("Trust") { session?.answer(.addNew, via: core) }
            } else {
                Button("Replace Trusted Key", role: .destructive) { session?.answer(.replace, via: core) }
            }
        } message: {
            if let conflict {
                let new = conflict.newFingerprint ?? "unknown"
                if first {
                    Text("Soltz has not connected to \(name) before. Trust it only if this is the server’s own key fingerprint:\n\n\(new)")
                } else {
                    let old = (conflict.storedEntries ?? []).map(\.fingerprint).joined(separator: "\n")
                    Text("The key of \(name) differs from the one trusted before. Someone may be intercepting the connection.\n\nTrusted:\n\(old.isEmpty ? "unknown" : old)\n\nNow presented:\n\(new)")
                }
            }
        }
    }
}
