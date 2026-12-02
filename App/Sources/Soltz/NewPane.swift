// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SwiftUI

/// One thing a new pane or tab can be.
struct NewChoice: Identifiable {
    let id: String
    let title: String
    let symbol: String
    var enabled = true
    /// The first of its kind: a rule stands before it in the menu.
    var parted = false
    let run: @MainActor () -> Void
}

/// What is asked wherever something new is opened, always the same way: the strip's "+" (a tab), a pane's two split
/// buttons (a pane at its right, or below it), a host's and a project's "+" in the sidebar, and ⇧⌘+. The answer is a
/// kind of pane, in the place it was asked from: that machine, that folder.
extension Workspace {
    /// The choices, from the pane it is asked from (`source`), or a project, or a host; `placement` is where the new
    /// one goes. On This Mac: a terminal, an editor, a web page. On a host: its terminal,
    /// an editor and its files, over a session it has connected (an editor needs one). From an editor, a new file
    /// or one of its folder's in place of one more editor.
    func newChoices(from source: TerminalSession? = nil, in project: Project? = nil, on host: String? = nil,
                    _ placement: Placement = .tab) -> [NewChoice] {
        let key = project?.host ?? host ?? source.map { self.key(ofSession: $0.id) } ?? Self.thisMac
        // A new pane goes beside the one with the keys: the pane it was asked from has them first.
        let begin = { [self] in if let source, placement != .tab { activatePane(of: source.id) } }
        // Asked from an editor, what is new is a file in it, not one more editor on its folder: a text with no file
        // yet (at its right, beside the file shown), or a file of the folder, searched for.
        let inEditor: [NewChoice]? = (project == nil ? source?.editor : nil).map { page in
            [NewChoice(id: "file", title: "New File", symbol: "doc.badge.plus", parted: true) { [self] in
                if let source { activatePane(of: source.id) }
                page.newFile(beside: placement == .right)
            }, NewChoice(id: "open", title: "Open File…", symbol: "magnifyingglass") { [self] in
                if let source { activatePane(of: source.id) }
                if page.search == nil { page.beginSearch() }
            }]
        }
        guard key != Self.thisMac else {
            // Where the pane is, asked when the choice is made: the process in front is the system's to say.
            let folder = { project?.root ?? source?.editor?.root ?? source?.front?.folder ?? source?.cwd }
            return [NewChoice(id: "terminal", title: "Terminal", symbol: "terminal") { [self] in
                begin()
                newLocalTerminal(placement, in: folder())
            }] + (inEditor ?? [NewChoice(id: "editor", title: "Editor", symbol: TerminalSession.editorSymbol, parted: true) { [self] in
                begin()
                newEditorPane(placement, from: project == nil ? source : nil, in: project?.root)
            }]) + [NewChoice(id: "web", title: "Web", symbol: TerminalSession.webSymbol) { [self] in
                begin()
                _ = newWebPane(placement)
            }]
        }
        // A session of the host to open another over: the pane asked from, else one connected.
        let over = { [self] in
            source?.args != nil ? source : sessions.values.first { self.key(ofSession: $0.id) == key && $0.args != nil && $0.isAttached && !$0.ended }
        }
        let saved = connections.first { $0.id == key }
        return [NewChoice(id: "terminal", title: "Terminal", symbol: "terminal") { [self] in
            begin()
            if let session = over() {
                duplicate(session, placement, files: false, in: project?.root)
            } else if let project {
                openTerminal(in: project)
            } else {
                openTab(for: Dragged(kind: .host, id: key))
            }
        }] + (inEditor ?? [NewChoice(id: "editor", title: "Editor", symbol: TerminalSession.editorSymbol, enabled: over() != nil, parted: true) { [self] in
            begin()
            over().map { duplicate($0, placement, editor: true, in: project?.root) }
        }]) + [NewChoice(id: "files", title: "Files", symbol: TerminalSession.filesSymbol, enabled: over() != nil || saved != nil) { [self] in
            begin()
            if let session = over() { duplicate(session, placement, files: true, in: project?.root) } else if let saved { connect(to: saved, files: true) }
        }]
    }

    /// The choices as a menu the arrows and Return answer (⇧⌘+).
    func newTabMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for choice in newChoices(from: activeSession) {
            if choice.parted { menu.addItem(.separator()) }
            let action = MenuAction(choice.run)
            let item = NSMenuItem(title: choice.title, action: #selector(MenuAction.run), keyEquivalent: "")
            (item.target, item.representedObject) = (action, action) // the item keeps it: a target is not retained
            item.image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil)
            item.isEnabled = choice.enabled
            menu.addItem(item)
        }
        return menu
    }
}

final class MenuAction: NSObject {
    private let action: @MainActor () -> Void
    init(_ action: @escaping @MainActor () -> Void) { self.action = action }
    @MainActor @objc func run() { action() }
}

/// The choices as the items of a menu: a `Menu`'s, or a context menu's.
struct NewItems: View {
    var source: TerminalSession?
    var project: Project?
    var host: String?
    var placement = Placement.tab
    @Environment(Workspace.self) private var workspace

    var body: some View {
        ForEach(workspace.newChoices(from: source, in: project, on: host, placement)) { choice in
            if choice.parted { Divider() }
            Button(action: choice.run) {
                Label(choice.title, systemImage: choice.symbol)
            }
            .disabled(!choice.enabled)
        }
    }
}
