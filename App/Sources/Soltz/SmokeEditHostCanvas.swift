// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzHostsUI

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)
extension Smoke {
    /// Edit host on the canvas (`EditHostCanvasView`), used as a user uses it, on an SSH host saved for the check (the
    /// smoke's own vault) and deleted after, never connected: its fields hold the host, a stored secret is never shown,
    /// the login switch, a Port of digits only, Escape saving nothing and Save saving the edit.
    static func canvasEditHost(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas Edit host card"
        var form = NewHostForm()
        (form.label, form.host, form.user, form.password) = ("Smoke edit", "10.9.9.8", "deploy", "stored-secret")
        guard let (made, secrets) = try? form.host(), await workspace.perform("seed", { try await workspace.save(made, secrets) }),
              let host = workspace.connections.first(where: { $0.id == made.id }) else { return check(name, false, "no host saved to edit") }
        defer {
            workspace.editing = nil
            Task { _ = await workspace.perform("seed") { try await workspace.delete(host) } }
        }
        workspace.editing = host
        func card() -> CardView? {
            func find(_ view: NSView) -> CardView? { (view as? CardView) ?? view.subviews.lazy.compactMap(find).first }
            return NSApp.windows.lazy.compactMap(\.attachedSheet).compactMap { $0.contentView.flatMap(find) }.first
        }
        guard await waitEditHost(until: { (card()?.root as? CardRoot)?.title == "Edit host" && card()?.firstField.map { ($0 as? NSControl)?.currentEditor() != nil } == true }),
              let canvas = card(), let root = canvas.root as? CardRoot, let window = canvas.window else {
            return check(name, false, "no Edit host card with its Label field taking the keys")
        }
        func elements() -> [NSObject & NSAccessibilityProtocol] { (canvas.accessibilityChildren() ?? []).compactMap { $0 as? NSObject & NSAccessibilityProtocol } }
        func element(_ label: String) -> (NSObject & NSAccessibilityProtocol)? { elements().first { $0.accessibilityLabel() == label } }
        func field(_ label: String) -> NSTextField? { canvas.subviews.compactMap { $0 as? NSTextField }.first { $0.cell?.accessibilityLabel() == label } }
        func type(_ text: String, into field: NSTextField?) {
            guard let field else { return }
            window.makeFirstResponder(field)
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        var save: PillControl? { root.actions.last }

        // The host in its fields; the stored password not shown, its field secure and asking "Unchanged".
        let read = elements().compactMap { $0.accessibilityLabel() }
        let filled = field("Label")?.stringValue == "Smoke edit" && field("Host")?.stringValue == "10.9.9.8" && field("Port")?.stringValue == "22"
            && field("Username")?.stringValue == "deploy"
        let secret = field("Password").map { $0 is NSSecureTextField && $0.stringValue.isEmpty && $0.placeholderString == "Unchanged" } == true
        check("\(name): VoiceOver reads the title and each row; the fields hold the host, the stored password is not shown (a secure field, Unchanged), Save is on",
              ["Edit host", "Label", "Host", "Port", "Username", "Log in with", "Password", "Cancel", "Save"].allSatisfy(read.contains) && filled && secret
                  && save?.enabled == true, "read \(read), filled \(filled), secret \(secret), save \(save?.enabled == true)")

        // Port takes digits only; Key asks for a key file (Save off, said beside it) and back.
        type("22a2", into: field("Port"))
        let digits = await waitEditHost(until: { field("Port")?.stringValue == "222" })
        _ = ((element("Log in with")?.accessibilityChildren() as? [NSAccessibilityElement]) ?? []).first { $0.accessibilityLabel() == "Key" }?
            .accessibilityPerformPress()
        let keyed = await waitEditHost(until: { element("Key file") != nil && element("Passphrase") != nil && save?.enabled == false
                && root.note == "Choose a key file." })
        _ = ((element("Log in with")?.accessibilityChildren() as? [NSAccessibilityElement]) ?? []).first { $0.accessibilityLabel() == "Password" }?
            .accessibilityPerformPress()
        let back = await waitEditHost(until: { element("Password") != nil && element("Key file") == nil && save?.enabled == true })
        check("\(name): Port takes digits only; Key asks for a key file with Save off and says so, Password brings it back",
              digits && keyed && back, "digits \(digits) (\(field("Port")?.stringValue ?? "")), key \(keyed) (\(root.note ?? "none")), back \(back)")

        // Escape: closed, nothing saved; again, a label typed and Return saves it.
        // Sent to the card's window as the key is, to whatever has the keys now (a field, or the canvas after a segment).
        let holder = window.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "none"
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                         characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53).map(window.sendEvent)
        let closed = await waitEditHost(until: { workspace.editing == nil })
        let unchanged = workspace.connections.first { $0.id == host.id }.map { $0.port == 22 } == true
        workspace.editing = workspace.connections.first { $0.id == host.id }
        var saved = false
        if await waitEditHost(until: { (card()?.root as? CardRoot)?.title == "Edit host" && card()?.window != nil }), let again = card() {
            let label = again.subviews.compactMap { $0 as? NSTextField }.first { $0.cell?.accessibilityLabel() == "Label" }
            if let label, let window = again.window {
                window.makeFirstResponder(label)
                (label.currentEditor() as? NSTextView)?.selectAll(nil)
                (label.currentEditor() as? NSTextView)?.insertText("Smoke edited", replacementRange: NSRange(location: NSNotFound, length: 0))
                (label.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            }
            saved = await waitEditHost(until: { workspace.editing == nil && workspace.connections.first { $0.id == host.id }?.name == "Smoke edited" })
        }
        check("\(name): Escape closes it and saves nothing; a label typed and Return saves it", closed && unchanged && saved,
              "closed \(closed) (the keys with \(holder)), unchanged \(unchanged), saved \(saved)")
    }

    private static func waitEditHost(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
