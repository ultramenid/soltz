// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzHostsUI
import SoltzModel

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)
extension Smoke {
    /// The full host editor on the canvas (`HostEditorCard`), used as a user uses it, on an FTP host saved for the check
    /// (the smoke's own vault) and deleted after, never connected: its rows read by VoiceOver, its fields holding the
    /// host, the stored password never shown, Port digits only, Anonymous Login writing the username, the form scrolling
    /// to Notes as it takes the keys and Return there a line's end, the Type changed to WebDAV with its own rows (Save
    /// off until the URL is one, then a warning for http), and Save saving it all.
    static func canvasHostEditor(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas full host editor"
        guard let ftp = try? Connection(json: ["id": .string(UUID().uuidString.lowercased()), "name": "Smoke files", "host": "files.local", "port": 21,
                                               "username": "deploy", "tags": [], "created_at": "", "updated_at": "", "clocks": [:],
                                               "connection_type": "ftp"]),
              await workspace.perform("seed", { try await workspace.save(ftp, HostSecrets(password: "stored-secret")) }),
              let host = workspace.connections.first(where: { $0.id == ftp.id }) else { return check(name, false, "no host saved to edit") }
        defer {
            workspace.editing = nil
            Task { _ = await workspace.perform("seed") { try await workspace.delete(host) } }
        }
        workspace.editing = host
        func card() -> CardView? {
            func find(_ view: NSView) -> CardView? { (view as? CardView) ?? view.subviews.lazy.compactMap(find).first }
            return NSApp.windows.lazy.compactMap(\.attachedSheet).compactMap { $0.contentView.flatMap(find) }.first
        }
        guard await waitHostEditor(until: { (card()?.root as? CardRoot)?.scroller != nil && card()?.firstField.map { ($0 as? NSControl)?.currentEditor() != nil } == true }),
              let canvas = card(), let root = canvas.root as? CardRoot, let scroller = root.scroller, let window = canvas.window else {
            return check(name, false, "no full Edit host card with its Label field taking the keys")
        }
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func elements() -> [NSObject & NSAccessibilityProtocol] { (canvas.accessibilityChildren() ?? []).compactMap { $0 as? NSObject & NSAccessibilityProtocol } }
        func element(_ label: String) -> (NSObject & NSAccessibilityProtocol)? { elements().first { $0.accessibilityLabel() == label } }
        func field(_ label: String) -> NSTextField? {
            views(canvas).compactMap { $0 as? NSTextField }.first { $0.cell?.accessibilityLabel() == label && !$0.isHiddenOrHasHiddenAncestor }
        }
        func type(_ text: String, into field: NSTextField?) {
            guard let field else { return }
            window.makeFirstResponder(field)
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        var save: PillControl? { root.actions.last }
        let opened = canvas.bounds.height // the card keeps it as the form changes (it was the sheet's own window's, less a margin each time)

        // Its rows read; the host in its fields, the stored password not shown (secure, "Unchanged").
        let read = elements().compactMap { $0.accessibilityLabel() }
        let rows = ["Edit host", "Type", "Label", "Host", "Port", "Username", "Tags", "Group", "Credentials", "Password", "Explicit FTPS (AUTH TLS)",
                    "Anonymous Login", "Notes", "Cancel", "Save"]
        let filled = field("Label")?.stringValue == "Smoke files" && field("Host")?.stringValue == "files.local" && field("Port")?.stringValue == "21"
            && field("Username")?.stringValue == "deploy"
        let secret = field("Password").map { $0 is NSSecureTextField && $0.stringValue.isEmpty && $0.placeholderString == "Unchanged" } == true
        check("\(name): VoiceOver reads the title, each row and section; the fields hold the host, the stored password is not shown, Save is on",
              rows.allSatisfy(read.contains) && filled && secret && save?.enabled == true,
              "missing \(rows.filter { !read.contains($0) }), filled \(filled), secret \(secret), save \(save?.enabled == true)")

        // Each field over its own row (the canvas's coordinates), as a user sees it beside its label.
        var misplaced: [String] = []
        for (number, section) in root.form.sections.enumerated() {
            for (index, row) in section.rows.enumerated() {
                guard let view = row.field, let superview = view.superview, !view.isHiddenOrHasHiddenAncestor else { continue }
                let rect = root.form.rect(ofRow: index, inSection: number), at = canvas.convert(view.frame, from: superview)
                if !rect.insetBy(dx: -1, dy: -1).contains(at) { misplaced.append("\(row.label ?? "?") \(at.minY.rounded()) not in \(rect.minY.rounded())–\(rect.maxY.rounded())") }
            }
        }
        check("\(name): each field lies over its own row", misplaced.isEmpty, "misplaced \(misplaced)")

        // Port takes digits only; Anonymous Login is the username "anonymous", and off again an empty one.
        type("2a1", into: field("Port"))
        let digits = await waitHostEditor(until: { field("Port")?.stringValue == "21" })
        _ = element("Anonymous Login")?.accessibilityPerformPress()
        let anonymous = await waitHostEditor(until: { field("Username")?.stringValue == "anonymous" })
        _ = element("Anonymous Login")?.accessibilityPerformPress()
        let named = await waitHostEditor(until: { field("Username")?.stringValue == "" })
        check("\(name): Port takes digits only; Anonymous Login writes the username and takes it back", digits && anonymous && named,
              "digits \(digits) (\(field("Port")?.stringValue ?? "")), anonymous \(anonymous), back \(named)")

        // Taller than the card: a trackpad's scroll moves the form and back; Notes, out of sight, is scrolled into it as it
        // takes the keys (one already in sight stays where it is); Return there a new line, not Save. How much is out of
        // sight is the smoke window's height: told, not assumed.
        let notes = views(canvas).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "Notes" }
        func inSight() -> Bool {
            guard let box = notes?.enclosingScrollView, let clip = box.superview else { return false }
            return clip.bounds.contains(box.frame)
        }
        func pull(_ dy: Int32) {
            guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0) else { return }
            wheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
            if let event = NSEvent(cgEvent: wheel) { _ = scroller.scroll(at: CGPoint(x: scroller.frame.midX, y: scroller.frame.midY), event: event) }
        }
        let tall = scroller.maxOffset > 0
        pull(-12)
        let scrolled = scroller.offset != 0
        pull(12)
        let back = await waitHostEditor(until: { abs(scroller.offset) < 0.5 })
        let hidden = !inSight()
        if let notes { window.makeFirstResponder(notes) }
        let revealed = await waitHostEditor(until: { inSight() && (!hidden || scroller.offset > 0) })
        notes?.insertText("first", replacementRange: NSRange(location: NSNotFound, length: 0))
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                        characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) { window.sendEvent(event) }
        notes?.insertText("second", replacementRange: NSRange(location: NSNotFound, length: 0))
        let lines = await waitHostEditor(until: { notes?.string == "first\nsecond" }) && workspace.editing != nil
        check("\(name): taller than the window, a scroll moves the form and back; Notes is in sight once it takes the keys (scrolled to where it was not); Return there is a new line, not Save",
              tall && scrolled && back && revealed && lines && abs(canvas.bounds.height - opened) < 0.5,
              "height \(opened) → \(canvas.bounds.height), tall \(tall) (by \(scroller.maxOffset), window \((window.sheetParent ?? window).frame.height)), scrolled \(scrolled), back \(back), Notes out of sight before \(hidden), revealed \(revealed) (offset \(scroller.offset)), lines \(lines) (\(notes?.string.debugDescription ?? "no notes"))")

        // Type › WebDAV: a Server URL in place of Host and Port, Save off until it is one, a warning for http, a Proxy row.
        let typePopUp = root.form.sections.first?.rows.first?.accessories.first as? CanvasPopUp
        if let typePopUp {
            let menu = typePopUp.makeMenu()
            if let index = menu.items.firstIndex(where: { $0.title == "WebDAV" }) { menu.performActionForItem(at: index) }
        }
        let webdav = await waitHostEditor(until: { field("Server URL") != nil && field("Host") == nil && save?.enabled == false
                && root.note == "Enter a valid server URL." && element("Proxy") != nil })
        type("http://dav.local/files", into: field("Server URL"))
        let warned = await waitHostEditor(until: { save?.enabled == true && elements().contains { $0.accessibilityLabel()?.hasPrefix("Warning: Not encrypted") == true } })
        check("\(name): Type › WebDAV has a Server URL with Save off until it is one, a warning for http, and a Proxy",
              webdav && warned, "webdav \(webdav) (note \(root.note ?? "none")), warned \(warned)")

        // Save: the kind, the URL and the notes saved, the card closed.
        _ = element("Save")?.accessibilityPerformPress()
        let saved = await waitHostEditor(until: {
            guard workspace.editing == nil, let now = workspace.connections.first(where: { $0.id == host.id }) else { return false }
            return now.connectionType == .webdav && now.webdavURL == "http://dav.local/files/" && now.notes == "first\nsecond"
        })
        check("\(name): Save saves the kind, its URL and the notes, and closes it", saved,
              "editing \(workspace.editing != nil), saved \(workspace.connections.first { $0.id == host.id }.map { "\($0.connectionType.rawValue) \($0.webdavURL ?? "-") \($0.notes.debugDescription)" } ?? "none")")
    }

    private static func waitHostEditor(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
