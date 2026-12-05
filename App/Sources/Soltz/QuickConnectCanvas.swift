// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzCore
import SoltzHostsUI
import SwiftUI

/// The login prompt as a card on the canvas: Host and Port (a saved host's are not edited here),
/// Username, Password or Private Key, Save to Host for a saved host; while connecting a spinner and its step at the
/// Pills' left, the form off. Its alerts stay the system's ("Couldn't Connect", the host key's question).
struct QuickConnectCanvasView: View {
    @ViewState var form: ConnectForm
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @ViewState private var pending: TerminalSession?
    @ViewState private var failure: String?

    var body: some View {
        let shows = QuickConnectCard.Shows(title: "Log In to \(form.connection.flatMap { $0.name?.isEmpty == false ? $0.name : nil } ?? form.host)",
                                           saved: form.connection != nil, useKey: form.useKey, keyFile: form.keyFile,
                                           step: pending.map { QuickConnectView.label(for: $0.step) }, complete: form.isComplete)
        QuickConnectCard(shows: shows, form: $form, cancel: cancel, connect: connect)
            .frame(width: QuickConnectCard.width, height: QuickConnectCard.height(shows))
            .alert("Couldn’t Connect", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            } message: {
                Text(failure ?? "")
            }
            .hostKeyAlert(pending, host: form.host, core: workspace.core)
    }

    private func connect() {
        guard pending == nil, form.isComplete else { return }
        let form = form
        let session = TerminalSession(title: "\(form.username)@\(form.host)", font: workspace.font)
        session.hostID = form.connection?.id
        session.showsFiles = form.files
        pending = session
        session.connectTask = Task {
            do {
                let key = try form.keyFile.map(HostEditor.readKey)
                if form.save, let host = form.connection { // upstream saves first and ignores a failure
                    try? await workspace.persistConnectAuth(to: host, form, key: key)
                }
                let args = try workspace.connectArgs(for: form.target(), login: form.login(key: key))
                try await workspace.connectSsh(session, form.files ? Workspace.forFiles(args) : args)
                guard pending === session else { return }
                dismiss()
                workspace.add(session)
                await workspace.connected(session)
            } catch {
                session.close()
                guard pending === session, !(error is CancellationError) else { return }
                pending = nil
                failure = describe(error)
            }
        }
    }

    private func cancel() {
        if let pending {
            pending.answer(.abort, via: workspace.core)
            pending.close() // cancels the connect
        }
        pending = nil
        dismiss()
    }
}

struct QuickConnectCard: NSViewRepresentable {
    struct Shows: Equatable {
        var title: String
        /// A saved host: its address is not edited here, and what is typed may be saved to it.
        var saved: Bool
        var useKey: Bool
        var keyFile: URL?
        /// While connecting, its step ("Authenticating…").
        var step: String?
        var complete: Bool
    }

    let shows: Shows
    let form: Binding<ConnectForm>
    let cancel: () -> Void
    let connect: () -> Void

    static let width = Theme.sheetWidth + 40

    static func height(_ shows: Shows) -> CGFloat {
        let first = 3 * 36 + 2
        let second = 37 + 1 + (shows.useKey ? 37 + 1 + 36 : 36) + (shows.saved ? 1 + 37 : 0)
        return CGFloat(60 + first + 10 + second + 20) + CardRoot.pillHeight + CardRoot.edge
    }

    func makeCoordinator() -> Coordinator { Coordinator(form) }

    func makeNSView(context: Context) -> CardView {
        let view = CardView() ?? CardView(renderer: nil)!
        let coordinator = context.coordinator
        for field in coordinator.allFields { view.addSubview(field) }
        let spinner = NSProgressIndicator()
        (spinner.style, spinner.controlSize, spinner.isDisplayedWhenStopped) = (.spinning, .small, false)
        view.addSubview(spinner)
        let root = CardRoot(form: CanvasForm(coordinator.sections(shows)))
        root.title = shows.title
        root.spinner = spinner
        let cancel = PillControl("Cancel", font: CardRoot.cancelFont) { [weak coordinator] in coordinator?.cancelling() }
        let connect = PillControl("Connect", font: CardRoot.actionFont, prominent: true) { [weak coordinator] in coordinator?.submit() }
        root.setActions([cancel, connect])
        view.root = root
        view.firstField = shows.saved ? coordinator.user : coordinator.host
        view.onDefaultAction = { [weak coordinator] in coordinator?.submit() }
        view.onCancelAction = { [weak coordinator] in coordinator?.cancelling() }
        (coordinator.view, coordinator.root, coordinator.connectPill, coordinator.spinner) = (view, root, connect, spinner)
        coordinator.show(form.wrappedValue)
        return view
    }

    func updateNSView(_ view: CardView, context: Context) {
        let coordinator = context.coordinator
        (coordinator.form, coordinator.cancelling, coordinator.connecting) = (form, cancel, connect)
        coordinator.show(form.wrappedValue)
        guard shows != coordinator.shows else { return }
        coordinator.update(shows, rows: shows.useKey != coordinator.shows?.useKey || shows.saved != coordinator.shows?.saved
                               || shows.keyFile != coordinator.shows?.keyFile)
        coordinator.shows = shows
        view.needsLayout = true
        view.setNeedsFrame()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CardView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var form: Binding<ConnectForm>
        var shows: Shows?
        var cancelling: () -> Void = {}
        var connecting: () -> Void = {}
        weak var view: CardView?
        var root: CardRoot?
        weak var connectPill: PillControl?
        weak var spinner: NSProgressIndicator?
        lazy var host = cardField("Host", prompt: "example.com", delegate: self)
        lazy var port = cardField("Port", prompt: "", delegate: self)
        lazy var user = cardField("Username", prompt: "", delegate: self)
        lazy var password = cardField("Password", prompt: "", secure: true, delegate: self)
        lazy var passphrase = cardField("Passphrase", prompt: "Optional", secure: true, delegate: self)
        let authentication = CanvasSegmented(["Password", "Private Key"])
        let key = CanvasButton("Choose…")
        let save = CanvasToggle()

        init(_ form: Binding<ConnectForm>) {
            self.form = form
            super.init()
            authentication.label = "Authentication"
            authentication.width = 157.5 // login.png: SwiftUI's segments are the widest title and 20 each
            key.label = "Private Key"
            authentication.onChange = { [weak self] index in self?.form.wrappedValue.useKey = index == 1 }
            save.onChange = { [weak self] in self?.form.wrappedValue.save = $0 }
            key.onPress = { [weak self] in self?.chooseKey() }
        }

        var allFields: [NSTextField] { [host, port, user, password, passphrase] }

        func sections(_ shows: Shows) -> [CanvasForm.Section] {
            var second = [CanvasForm.Row("Authentication", accessories: [authentication])]
            second += shows.useKey ? [CanvasForm.Row("Private Key", accessories: [key]), CanvasForm.Row("Passphrase", field: passphrase)]
                : [CanvasForm.Row("Password", field: password)]
            if shows.saved { second.append(CanvasForm.Row("Save to Host", accessories: [save])) }
            return [CanvasForm.Section(rows: [CanvasForm.Row("Host", field: host), CanvasForm.Row("Port", field: port),
                                              CanvasForm.Row("Username", field: user)]),
                    CanvasForm.Section(rows: second)]
        }

        func show(_ form: ConnectForm) {
            for (field, text) in [(host, form.host), (port, String(form.port)), (user, form.username), (password, form.password),
                                  (passphrase, form.passphrase)] where field.currentEditor() == nil && field.stringValue != text {
                field.stringValue = text
            }
            authentication.selectedIndex = form.useKey ? 1 : 0
            save.isOn = form.save
        }

        func update(_ shows: Shows, rows: Bool) {
            root?.title = shows.title
            if rows {
                key.title = shows.keyFile?.lastPathComponent ?? "Choose…"
                root?.form.sections = sections(shows)
                password.isHidden = shows.useKey
                passphrase.isHidden = !shows.useKey
                var stops: [CanvasKeyStop] = shows.saved ? [] : [.view(host), .view(port)]
                stops += [.view(user), .control(authentication)]
                stops += shows.useKey ? [.control(key), .view(passphrase)] : [.view(password)]
                if shows.saved { stops.append(.control(save)) }
                view?.keyStops = stops + (root?.actions.map { .control($0) } ?? [])
            }
            // A saved host's address is not edited here: a login typed for another address and saved would be stored
            // under this host, and sent to it from then on.
            let connecting = shows.step != nil
            host.isEnabled = !shows.saved && !connecting
            port.isEnabled = !shows.saved && !connecting
            for field in [user, password, passphrase] { field.isEnabled = !connecting }
            for control in [authentication, key, save] as [CanvasControl] { control.enabled = !connecting }
            root?.note = shows.step
            if connecting { spinner?.startAnimation(nil) } else { spinner?.stopAnimation(nil) }
            connectPill?.enabled = shows.complete && !connecting
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            let text = field.stringValue
            switch field {
            case host: form.wrappedValue.host = text
            case port: if let number = Int(text.trimmingCharacters(in: .whitespaces)) { form.wrappedValue.port = number }
            case user: form.wrappedValue.username = text
            case password: form.wrappedValue.password = text
            case passphrase: form.wrappedValue.passphrase = text
            default: break
            }
        }

        func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): submit()
            case #selector(NSResponder.cancelOperation(_:)): cancelling()
            default: return false
            }
            return true
        }

        func submit() {
            guard connectPill?.enabled == true else { return }
            connecting()
        }

        /// The system's open panel over the card, for a private key.
        func chooseKey() {
            guard let window = view?.window else { return }
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                MainActor.assumeIsolated { self?.form.wrappedValue.keyFile = url }
            }
        }
    }
}
