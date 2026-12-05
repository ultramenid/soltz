// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)
extension Smoke {
    /// New host on the canvas (`NewHostCanvasView`), used as a user uses it, never connecting: typed into through the
    /// fields' own editors (a pasted `user@host:port` spreads to its three fields), Log in with Key and back, the
    /// problem said and Connect off while there is one (Return then does nothing), Tab's way round, VoiceOver, and Escape.
    static func canvasNewHost(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas New host card"
        defer { workspace.newHost = nil }
        workspace.newHost = NewHostForm()
        func card() -> CardView? {
            func find(_ view: NSView) -> CardView? { (view as? CardView) ?? view.subviews.lazy.compactMap(find).first }
            return NSApp.windows.lazy.compactMap(\.attachedSheet).compactMap { $0.contentView.flatMap(find) }.first
        }
        guard await waitNewHost(until: { (card()?.root as? CardRoot)?.title == "New host" && card()?.firstField.map { ($0 as? NSControl)?.currentEditor() != nil } == true }),
              let canvas = card(), let root = canvas.root as? CardRoot, let window = canvas.window,
              canvas.firstField is NSTextField else {
            return check(name, false, "no New host card with its Label field taking the keys")
        }
        func elements() -> [NSObject & NSAccessibilityProtocol] { (canvas.accessibilityChildren() ?? []).compactMap { $0 as? NSObject & NSAccessibilityProtocol } }
        func element(_ label: String) -> (NSObject & NSAccessibilityProtocol)? { elements().first { $0.accessibilityLabel() == label } }
        /// The field over the row called `label` (its cell is what VoiceOver reads).
        func field(_ label: String) -> NSTextField? {
            canvas.subviews.compactMap { $0 as? NSTextField }.first { $0.cell?.accessibilityLabel() == label }
        }
        func type(_ text: String, into field: NSTextField?) {
            guard let field else { return }
            window.makeFirstResponder(field)
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        var connect: PillControl? { root.actions.last }

        // VoiceOver: the title, the fields by their rows, Log in with, Cancel and Connect (off: no host yet).
        let read = elements().compactMap { $0.accessibilityLabel() }
        let expected = ["New host", "Label", "Host", "Port", "Username", "Log in with", "Password", "Cancel", "Connect"]
        let inOrder = expected.allSatisfy(read.contains) && connect?.enabled == false
        check("\(name): VoiceOver reads the title, each field by its row, Log in with, Cancel and Connect, which is off with no host",
              inOrder, "read \(read)")

        // A pasted user@host:port spreads to its fields; a host with a space is a problem said beside Connect, which is off.
        type("deploy@10.9.9.9:2222", into: field("Host"))
        let spread = await waitNewHost(until: { field("Host")?.stringValue == "10.9.9.9" && field("Username")?.stringValue == "deploy"
                && field("Port")?.stringValue == "2222" && connect?.enabled == true })
        type("a b", into: field("Host"))
        let said = await waitNewHost(until: { root.note == "A host has no spaces." && connect?.enabled == false })
        if let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                         context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            _ = window.performKeyEquivalent(with: enter) // Return with a problem: nothing
        }
        let stayed = workspace.newHost != nil
        type("10.9.9.9", into: field("Host"))
        check("\(name): a pasted user@host:port fills Host, Username and Port; a host with a space is said and Connect is off, Return does nothing",
              spread && said && stayed, "spread \(spread), said \(said) (\(root.note ?? "none")), stayed \(stayed)")

        // Log in with Key: the key file's Pill and the passphrase in the password's place; and back.
        let segments = (element("Log in with")?.accessibilityChildren() as? [NSAccessibilityElement]) ?? []
        _ = segments.first { $0.accessibilityLabel() == "Key" }?.accessibilityPerformPress()
        let keyed = await waitNewHost(until: { element("Key file") != nil && element("Passphrase") != nil && field("Password")?.isHidden == true })
        let stops = canvas.keyStops.count
        let groups = workspace.folders.contains { $0.objectType == .connection && $0.deletedAt == nil }
        _ = ((element("Log in with")?.accessibilityChildren() as? [NSAccessibilityElement]) ?? []).first { $0.accessibilityLabel() == "Password" }?
            .accessibilityPerformPress()
        let back = await waitNewHost(until: { element("Password") != nil && element("Key file") == nil && field("Passphrase")?.isHidden == true })
        type("secret", into: field("Password"))
        let secure = field("Password") is NSSecureTextField && workspace.newHost != nil
        check("\(name): Log in with Key shows the key file and passphrase (Tab has \(stops) stops), Password brings the password back; secrets are typed in secure fields",
              keyed && back && secure && stops == (groups ? 10 : 9), "key \(keyed), back \(back), secure \(secure), stops \(stops)")

        // Escape in a field: the card goes, nothing saved.
        let hosts = workspace.connections.count
        (field("Password")?.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        let closed = await waitNewHost(until: { workspace.newHost == nil })
        check("\(name): Escape closes it and saves nothing", closed && workspace.connections.count == hosts,
              "closed \(closed), hosts \(hosts) → \(workspace.connections.count)")
    }

    private static func waitNewHost(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
