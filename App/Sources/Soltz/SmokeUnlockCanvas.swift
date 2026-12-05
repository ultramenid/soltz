// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)
extension Smoke {
    /// The vault's lock on the canvas (`UnlockVaultCanvasView`), used as a user uses it, never unlocking or quitting: what
    /// it is for read over the field, the password typed in a secure field, Unlock off until something is typed, Quit
    /// Soltz and Unlock as buttons, and Escape leaving it where it is.
    static func canvasUnlock(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas vault lock"
        defer { workspace.vaultLocked = false }
        workspace.vaultLocked = true
        func card() -> CardView? {
            func find(_ view: NSView) -> CardView? { (view as? CardView) ?? view.subviews.lazy.compactMap(find).first }
            return NSApp.windows.lazy.compactMap(\.attachedSheet).compactMap { $0.contentView.flatMap(find) }.first
        }
        guard await waitUnlock(until: { (card()?.firstField as? NSControl)?.currentEditor() != nil }),
              let canvas = card(), let root = canvas.root as? CardRoot, let field = canvas.firstField as? NSTextField,
              let editor = field.currentEditor() as? NSTextView else {
            return check(name, false, "no lock card with its field taking the keys")
        }
        func read() -> [(label: String, role: String, pressable: Bool)] {
            (canvas.accessibilityChildren() ?? []).compactMap { child -> (String, String, Bool)? in
                guard let element = child as? NSObject & NSAccessibilityProtocol, let label = element.accessibilityLabel() else { return nil }
                return (label, element.accessibilityRole()?.rawValue ?? "",
                        element.isAccessibilitySelectorAllowed(#selector(NSAccessibilityProtocol.accessibilityPerformPress)))
            }
        }
        let empty = read()
        editor.insertText("not the password", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typed = await waitUnlock(until: { root.actions.last?.enabled == true })
        let filled = read()
        check("\(name): VoiceOver reads what it is for, the Master Password field, Quit Soltz and Unlock (off until a password is typed)",
              empty.map { $0.label } == [UnlockCard.header, "Master Password", "Quit Soltz", "Unlock"]
                  && empty.contains { $0.label == "Master Password" && $0.role == "AXTextField" }
                  && empty.contains { $0.label == "Unlock" && !$0.pressable } && typed && filled.contains { $0.label == "Unlock" && $0.pressable }
                  && field is NSSecureTextField,
              "read \(empty.map { "\($0.label) (\($0.role)\($0.pressable ? ", pressable" : ""))" }), typed \(typed)")
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try? await Task.sleep(for: .milliseconds(300))
        check("\(name): Escape does not dismiss it", workspace.vaultLocked && card() != nil, "")
    }

    private static func waitUnlock(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
