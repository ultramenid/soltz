// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SwiftUI

/// Find in a terminal's history (⌘F): a card over the pane's top right corner. It finds as it is typed in, from the
/// newest line up; Return goes on up through the history, Shift-Return back down (⌘G, ⇧⌘G), Escape closes it. The
/// match is the terminal's selection, so it stays copyable once the bar has closed.
struct FindBar: View {
    let session: TerminalSession
    @Environment(Workspace.self) private var workspace
    @FocusState private var focused: Bool

    var body: some View {
        if let find = session.find {
            HStack(spacing: Theme.barInset) {
                Image(systemName: "magnifyingglass").font(Theme.chrome).foregroundStyle(.secondary)
                TextField("Find", text: Binding(get: { find.text }, set: { workspace.find($0, in: session) }),
                          prompt: Text("Find in history"))
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .frame(width: Theme.fieldWidth)
                    .focused($focused)
                    .onSubmit { workspace.findAgain(older: !NSEvent.modifierFlags.contains(.shift), in: session) }
                    .onKeyPress(.escape) {
                        workspace.endFind(session)
                        return .handled
                    }
                Text(find.text.isEmpty ? "" : find.place.total == 0 ? "None" : "\(find.place.current ?? 0) of \(find.place.total)")
                    .font(Theme.caption).monospacedDigit().foregroundStyle(.secondary)
                    .fixedSize()
                Button("Older Match", systemImage: "chevron.up") { workspace.findAgain(older: true, in: session) }
                    .help("Older (Return)")
                Button("Newer Match", systemImage: "chevron.down") { workspace.findAgain(older: false, in: session) }
                    .help("Newer (Shift-Return)")
                Button("Close", systemImage: "xmark") { workspace.endFind(session) }
                    .help("Close (Escape)")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(Theme.chrome)
            .padding(.horizontal, Theme.barInset * 2)
            .frame(height: Theme.searchField)
            .glassEffect(.regular, in: .capsule)
            .padding(Theme.barInset)
            .transition(Theme.arrival)
            .onAppear { focused = true }
            .onChange(of: find.asked) { focused = true }
        }
    }
}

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
