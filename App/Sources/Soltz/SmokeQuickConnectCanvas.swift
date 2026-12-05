// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)
extension Smoke {
    /// The login prompt on the canvas (`QuickConnectCanvasView`), used as a user uses it, never connecting: a quick
    /// connect's Host and Port typed in their fields, Connect off until the form is complete, Private Key and back, the
    /// secret in a secure field, VoiceOver, and Escape; a saved host's address not editable, with Save to Host.
    static func canvasQuickConnect(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas login card"
        defer { workspace.connectForm = nil }
        func card() -> CardView? {
            func find(_ view: NSView) -> CardView? { (view as? CardView) ?? view.subviews.lazy.compactMap(find).first }
            return NSApp.windows.lazy.compactMap(\.attachedSheet).compactMap { $0.contentView.flatMap(find) }.first
        }
        func open(_ form: ConnectForm) async -> (CardView, CardRoot)? {
            workspace.connectForm = form
            guard await waitLogin(until: { card()?.firstField.map { ($0 as? NSControl)?.currentEditor() != nil } == true }),
                  let canvas = card(), let root = canvas.root as? CardRoot else { return nil }
            return (canvas, root)
        }

        guard let (canvas, root) = await open(ConnectForm()), let window = canvas.window else {
            return check(name, false, "no login card with its Host field taking the keys")
        }
        func field(_ label: String) -> NSTextField? { canvas.subviews.compactMap { $0 as? NSTextField }.first { $0.cell?.accessibilityLabel() == label } }
        func element(_ label: String) -> (NSObject & NSAccessibilityProtocol)? {
            (canvas.accessibilityChildren() ?? []).compactMap { $0 as? NSObject & NSAccessibilityProtocol }.first { $0.accessibilityLabel() == label }
        }
        func type(_ text: String, into field: NSTextField?) {
            guard let field else { return }
            window.makeFirstResponder(field)
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        let connect = root.actions.last

        // A quick connect: Connect off until there is a host and a user; the title names the host.
        let offAtFirst = connect?.enabled == false
        type("10.9.9.9", into: field("Host"))
        type("2200", into: field("Port"))
        type("deploy", into: field("Username"))
        let complete = await waitLogin(until: { connect?.enabled == true }) // the card's own form, not `workspace.connectForm`
        let read = (canvas.accessibilityChildren() ?? []).compactMap { ($0 as? NSObject & NSAccessibilityProtocol)?.accessibilityLabel() }
        check("\(name): Connect is off until Host and Username are typed; VoiceOver reads the title, the fields, Authentication, Cancel and Connect",
              offAtFirst && complete && ["Host", "Port", "Username", "Authentication", "Password", "Cancel", "Connect"].allSatisfy(read.contains)
                  && read.first?.hasPrefix("Log In to") == true,
              "off at first \(offAtFirst), complete \(complete), read \(read)")

        // Private Key and back; the password is typed in a secure field.
        let segments = (element("Authentication")?.accessibilityChildren() as? [NSAccessibilityElement]) ?? []
        _ = segments.first { $0.accessibilityLabel() == "Private Key" }?.accessibilityPerformPress()
        let keyed = await waitLogin(until: { element("Private Key") != nil && element("Passphrase") != nil && field("Password")?.isHidden == true })
        _ = ((element("Authentication")?.accessibilityChildren() as? [NSAccessibilityElement]) ?? []).first { $0.accessibilityLabel() == "Password" }?
            .accessibilityPerformPress()
        let back = await waitLogin(until: { element("Password") != nil && field("Passphrase")?.isHidden == true })
        check("\(name): Private Key shows its button and the passphrase; Password brings the secure password field back",
              keyed && back && field("Password") is NSSecureTextField, "key \(keyed), back \(back)")

        // Escape closes it, and nothing connects.
        let sessions = workspace.sessions.count
        // Sent to the card's window as the key is, to whatever has the keys now (a field, or the canvas after a segment).
        let holder = window.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "none"
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                         characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53).map(window.sendEvent)
        let closed = await waitLogin(until: { workspace.connectForm == nil })
        check("\(name): Escape closes it and connects nothing", closed && workspace.sessions.count == sessions, "closed \(closed), the keys with \(holder)")

        // A saved host: its address is not edited here, and Save to Host is offered.
        _ = await waitLogin(until: { card() == nil })
        if let host = workspace.connections.first, let (saved, _) = await open(ConnectForm(host)) {
            let locked = saved.subviews.compactMap { $0 as? NSTextField }.filter { ["Host", "Port"].contains($0.cell?.accessibilityLabel() ?? "") }
                .allSatisfy { !$0.isEnabled }
            let offered = (saved.accessibilityChildren() ?? []).contains { ($0 as? NSAccessibilityElement)?.accessibilityLabel() == "Save to Host" }
            workspace.connectForm = nil
            check("\(name): a saved host's Host and Port are not editable, and Save to Host is offered", locked && offered,
                  "locked \(locked), offered \(offered)")
        }
    }

    private static func waitLogin(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
