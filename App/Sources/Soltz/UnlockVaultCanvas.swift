// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzCore
import SwiftUI

/// The vault's master password as a card on the canvas: what it is for over the field, a secure field,
/// why the last try failed under it; Quit Soltz and Unlock as Pills (the design's rule), Unlock on Return. It cannot be
/// dismissed: saved hosts need the vault's secrets.
struct UnlockVaultCanvasView: View {
    @Environment(Workspace.self) private var workspace
    @ViewState private var password = ""
    @ViewState private var failure: String?
    @ViewState private var unlocking = false

    var body: some View {
        let shows = UnlockCard.Shows(failure: failure, unlocking: unlocking, canUnlock: !password.isEmpty && !unlocking)
        UnlockCard(shows: shows, password: $password, unlock: unlock)
            .frame(width: UnlockCard.width, height: UnlockCard.height(shows))
            .interactiveDismissDisabled()
    }

    private func unlock() {
        guard !password.isEmpty, !unlocking else { return }
        unlocking = true
        Task {
            do {
                try await workspace.core.vaultUnlock(masterPassword: password)
                workspace.vaultLocked = false
                await workspace.reload()
                workspace.reopenWorkspace()
            } catch VaultError.WrongKey {
                failure = "That password is incorrect."
            } catch {
                failure = describe(error)
            }
            unlocking = false
        }
    }
}

struct UnlockCard: NSViewRepresentable {
    struct Shows: Equatable {
        var failure: String?
        var unlocking: Bool
        var canUnlock: Bool
    }

    let shows: Shows
    let password: Binding<String>
    let unlock: () -> Void

    static let width: CGFloat = 400
    static let header = "Enter your master password to unlock your saved hosts."
    /// No title: the form 20 down (the Form's own inset). unlock.png: the old push buttons (20 tall) were centred 46
    /// under the section and 25.5 over the card's edge; the 26-pt Pills keep that centre, so the card is 3 points taller.
    static let formTop: CGFloat = 20, actionsGap: CGFloat = 33

    static func root(_ shows: Shows, field: NSView?) -> CardRoot {
        let root = CardRoot(form: CanvasForm(sections(shows, field: field)))
        (root.formTop, root.actionsGap) = (formTop, actionsGap)
        return root
    }

    static func sections(_ shows: Shows, field: NSView?) -> [CanvasForm.Section] {
        [CanvasForm.Section(header: header, footer: shows.failure, footerSymbol: "exclamationmark.triangle", rows: [CanvasForm.Row("Master Password", field: field)])]
    }

    static func height(_ shows: Shows) -> CGFloat { root(shows, field: NSView()).height(forWidth: width) }

    func makeCoordinator() -> Coordinator { Coordinator(password) }

    func makeNSView(context: Context) -> CardView {
        let view = CardView() ?? CardView(renderer: nil)!
        let coordinator = context.coordinator
        let field = cardField("Master Password", prompt: "", secure: true, delegate: coordinator)
        view.addSubview(field)
        let spinner = NSProgressIndicator()
        (spinner.style, spinner.controlSize, spinner.isDisplayedWhenStopped) = (.spinning, .small, false)
        view.addSubview(spinner)
        let root = Self.root(shows, field: field)
        root.spinner = spinner
        let quit = PillControl("Quit Soltz", font: CardRoot.cancelFont) { NSApp.terminate(nil) }
        let unlock = PillControl("Unlock", font: CardRoot.actionFont, prominent: true) { [weak coordinator] in coordinator?.submit() }
        root.setActions([quit, unlock])
        view.root = root
        view.firstField = field
        view.keyStops = [.view(field), .control(quit), .control(unlock)]
        view.onDefaultAction = { [weak coordinator] in coordinator?.submit() }
        (coordinator.field, coordinator.root, coordinator.unlockPill, coordinator.spinner) = (field, root, unlock, spinner)
        return view
    }

    func updateNSView(_ view: CardView, context: Context) {
        let coordinator = context.coordinator
        (coordinator.password, coordinator.unlocking) = (password, unlock)
        guard shows != coordinator.shows else { return }
        if shows.failure != coordinator.shows?.failure, let field = coordinator.field {
            coordinator.root?.form.sections = Self.sections(shows, field: field)
        }
        coordinator.shows = shows
        coordinator.field?.isEnabled = !shows.unlocking
        coordinator.unlockPill?.enabled = shows.canUnlock
        if shows.unlocking { coordinator.spinner?.startAnimation(nil) } else { coordinator.spinner?.stopAnimation(nil) }
        view.needsLayout = true
        view.setNeedsFrame()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CardView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var password: Binding<String>
        var unlocking: () -> Void = {}
        var shows: Shows?
        weak var field: NSTextField?
        var root: CardRoot?
        weak var unlockPill: PillControl?
        weak var spinner: NSProgressIndicator?

        init(_ password: Binding<String>) { self.password = password }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField, field === self.field else { return }
            password.wrappedValue = field.stringValue
        }

        /// Return in the field unlocks; Escape does nothing (the card cannot be dismissed).
        func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): submit()
            case #selector(NSResponder.cancelOperation(_:)): break
            default: return false
            }
            return true
        }

        func submit() {
            guard shows?.canUnlock == true else { return }
            unlocking()
        }
    }
}
