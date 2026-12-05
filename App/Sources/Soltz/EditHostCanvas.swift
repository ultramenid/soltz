// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzHostsUI
import SoltzModel
import SwiftUI

/// Edit host for an SSH host as a card on the canvas: the rows HostEditor shows at New host's width (Label, Host, Port,
/// Username or the identity's, a Group while there are groups; an Identity while there are some; Log in with, an SSH
/// Key while there are some, the key file, its passphrase or the password), the system's own text fields over them,
/// secure for the secrets, the stored ones never shown ("Unchanged"). Cancel and Save, Save on Return while nothing
/// is missing. A host of another kind has HostEditor's full form (`HostEditorCard`).
struct EditHostCanvasView: View {
    let host: Connection
    @Environment(Workspace.self) private var workspace
    @ViewState private var form: HostForm
    @ViewState private var storedKey: String?
    @ViewState private var keyProblem: String?
    @ViewState private var serialPorts: [String] = []

    init(host: Connection) {
        self.host = host
        _form = ViewState(initialValue: HostForm(host, isNew: false))
    }

    var body: some View {
        Group {
            if form.type == .ssh { // New host's rows, as HostEditor's compact form was for SSH
                let shows = EditHostCard.Shows(form, workspace: workspace, storedKey: storedKey, keyProblem: keyProblem)
                EditHostCard(shows: shows, form: $form, keyProblem: $keyProblem, cancel: { workspace.editing = nil }, save: save)
                    .frame(width: Theme.sheetWidth, height: EditHostCard.height(shows))
            } else {
                let shows = HostEditorCard.Shows(form, workspace: workspace, detectedPorts: serialPorts)
                HostEditorCard(shows: shows, form: $form, cancel: { workspace.editing = nil }, save: save)
                    .frame(width: HostEditorCard.width, height: HostEditorCard.height(shows))
            }
        }
        .glassSheet()
        .task { storedKey = await workspace.keySummary(of: host) }
        .task(id: form.type) {
            guard form.type == .serial, serialPorts.isEmpty else { return }
            serialPorts = await Task.detached(priority: .userInitiated) { HostEditor.detectedSerialPorts() }.value
        }
    }

    private func save() {
        let (connection, secrets) = form.finalized(identities: workspace.identities)
        workspace.change("Couldn’t Save the Host") { try await workspace.save(connection, secrets) }
        workspace.editing = nil
    }
}

struct EditHostCard: NSViewRepresentable {
    /// What the card shows of the form: which rows, and the choices of its pop-ups.
    struct Shows: Equatable {
        struct Choice: Equatable {
            var id: String
            var label: String
        }

        var groups: [Choice]
        var groupID: String?
        var identities: [Choice]
        var identityID: String?
        /// The identity's own username and way in, shown in place of the fields (`LabeledContent` in HostEditor).
        var identityUser: String?
        var identitySigns: String?
        var useKey: Bool
        var keys: [Choice]
        var keyID: String?
        var keyTitle: String
        var keyTip: String
        var passphrasePrompt: String
        var keyProblem: String?
        var problem: String?

        @MainActor init(_ form: HostForm, workspace: Workspace, storedKey: String?, keyProblem: String?) {
            let vault = form.connection.vaultID
            groups = HostRules.folderChoices(workspace.folders, vaultID: vault).map { Choice(id: $0.id, label: $0.label) }
            groupID = form.connection.folderID
            identities = workspace.identities.filter { $0.deletedAt == nil && $0.vaultID == vault }.map { Choice(id: $0.id, label: $0.name ?? $0.username) }
            identityID = form.connection.identityID
            let identity = workspace.identities.first { $0.id == form.connection.identityID && $0.deletedAt == nil }
            identityUser = identity?.username
            identitySigns = identity.map { $0.keyID == nil ? "Password" : "SSH key" }
            useKey = form.useKey
            keys = workspace.keys.filter { $0.deletedAt == nil && $0.vaultID == vault }.map { Choice(id: $0.id, label: $0.name ?? $0.keyType ?? $0.id) }
            keyID = form.keyID
            let stored = form.keyFileName == nil && form.hadInlineKey
            keyTitle = form.keyFileName ?? (form.hadInlineKey ? storedKey ?? "Stored key" : "Choose…")
            keyTip = stored ? "\(storedKey ?? "The stored key") is kept; choose a file to replace it" : "Choose a private key, such as ~/.ssh/id_ed25519"
            passphrasePrompt = stored ? "Unchanged" : "If the key has one"
            self.keyProblem = keyProblem
            problem = form.missingRequired
        }

        var showsGroup: Bool { !groups.isEmpty || groupID != nil }
        var showsIdentity: Bool { !identities.isEmpty || identityID != nil }
        /// HostEditor's login rows: none while an identity signs in.
        var showsLogin: Bool { identityID == nil }
        var showsKeys: Bool { showsLogin && useKey && (!keys.isEmpty || keyID != nil) }
        var showsKeyFile: Bool { showsLogin && useKey && keyID == nil }
        var showsPassword: Bool { showsLogin && !useKey }

        /// A pop-up's titles: None, the choices, and the current one when it is none of them.
        static func titles(_ choices: [Choice], current: String?, missing: String) -> [String] {
            ["None"] + choices.map(\.label) + (current.map { id in choices.contains { $0.id == id } ? [] : [missing] } ?? [])
        }

        static func index(_ choices: [Choice], current: String?) -> Int {
            guard let current else { return 0 }
            return choices.firstIndex { $0.id == current }.map { $0 + 1 } ?? choices.count + 1
        }
    }

    let shows: Shows
    let form: Binding<HostForm>
    let keyProblem: Binding<String?>
    let cancel: () -> Void
    let save: () -> Void

    /// The card's height: its rows, measured as the card lays them out.
    static func height(_ shows: Shows) -> CGFloat {
        let controls = Controls(nil)
        controls.update(shows)
        return CardRoot(form: CanvasForm(controls.sections(shows))).height(forWidth: Theme.sheetWidth)
    }

    func makeCoordinator() -> Coordinator { Coordinator(form, keyProblem) }

    func makeNSView(context: Context) -> CardView {
        let view = CardView() ?? CardView(renderer: nil)!
        let coordinator = context.coordinator
        let controls = coordinator.controls
        for field in controls.fields { view.addSubview(field) }
        let root = CardRoot(form: CanvasForm(controls.sections(shows)))
        root.title = "Edit host"
        let cancel = PillControl("Cancel", font: CardRoot.cancelFont) { [weak coordinator] in coordinator?.cancelling() }
        let save = PillControl("Save", font: CardRoot.actionFont, prominent: true) { [weak coordinator] in coordinator?.submit() }
        root.setActions([cancel, save])
        view.root = root
        view.firstField = controls.label
        view.onDefaultAction = { [weak coordinator] in coordinator?.submit() }
        view.onCancelAction = { [weak coordinator] in coordinator?.cancelling() }
        (coordinator.view, coordinator.root, coordinator.savePill) = (view, root, save)
        coordinator.show(form.wrappedValue)
        return view
    }

    func updateNSView(_ view: CardView, context: Context) {
        let coordinator = context.coordinator
        (coordinator.form, coordinator.cancelling, coordinator.saving) = (form, cancel, save)
        coordinator.show(form.wrappedValue)
        guard shows != coordinator.shows else { return }
        coordinator.shows = shows
        coordinator.update(shows)
        view.needsLayout = true
        view.setNeedsFrame()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CardView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    /// The fields and controls of the rows, and which rows there are: the card's own, and a measuring one's.
    @MainActor final class Controls {
        let label, host, port, user, password, passphrase: NSTextField
        let group = CanvasPopUp([.title("None")]), identity = CanvasPopUp([.title("None")]), key = CanvasPopUp([.title("None")])
        let login = CanvasSegmented(["Password", "Key"])
        let loginRoom = CanvasGap(width: (Theme.fieldWidth - NewHostCard.segmentsWidth) / 2)
        /// HostEditor's `.glass` button: 20 tall in a 37-pt row (host-editor-key.png), where New host's Pill is 22 in 38.
        let keyFile = PillControl("Choose…", font: ControlLook.font, height: 20)
        /// The identity's username and its way in, as plain values.
        let identityUser = CanvasLabel("", secondary: true), identitySigns = CanvasLabel("", secondary: true)

        init(_ delegate: NSTextFieldDelegate?) {
            label = cardField("Label", prompt: "My Server (optional)", delegate: delegate)
            host = cardField("Host", prompt: "192.168.1.1", delegate: delegate)
            port = cardField("Port", prompt: "22", delegate: delegate)
            user = cardField("Username", prompt: "root", delegate: delegate)
            password = cardField("Password", prompt: "Unchanged", secure: true, delegate: delegate)
            passphrase = cardField("Passphrase", prompt: "If the key has one", secure: true, delegate: delegate)
            login.width = NewHostCard.segmentsWidth
            (login.label, group.label, identity.label, key.label, keyFile.label) = ("Log in with", "Group", "Identity", "SSH Key", "Key file")
        }

        var fields: [NSTextField] { [label, host, port, user, password, passphrase] }

        /// HostEditor's pickers and values are rows as tall as its fields (edit-host.png: Group 381–417), not New host's 37.
        static let pickerRow: CGFloat = 36

        func update(_ shows: Shows) {
            group.items = Shows.titles(shows.groups, current: shows.groupID, missing: "Missing Group").map { .title($0) }
            group.selectedIndex = Shows.index(shows.groups, current: shows.groupID)
            identity.items = Shows.titles(shows.identities, current: shows.identityID, missing: "Unavailable Identity").map { .title($0) }
            identity.selectedIndex = Shows.index(shows.identities, current: shows.identityID)
            key.items = Shows.titles(shows.keys, current: shows.keyID, missing: "Unavailable Key").map { .title($0) }
            key.selectedIndex = Shows.index(shows.keys, current: shows.keyID)
            login.selectedIndex = shows.useKey ? 1 : 0
            keyFile.title = NewHostCard.Coordinator.middle(shows.keyTitle, Theme.fieldWidth + 36) // room for a key's type and comment
            keyFile.toolTip = shows.keyTip
            passphrase.placeholderString = shows.passphrasePrompt
            identityUser.text = shows.identityUser ?? ""
            identitySigns.text = shows.identitySigns ?? ""
            // A field of no row is not over the card.
            user.isHidden = shows.identityUser != nil
            password.isHidden = !shows.showsPassword
            passphrase.isHidden = !shows.showsKeyFile
        }

        /// The rows as HostEditor has them at New host's width.
        func sections(_ shows: Shows) -> [CanvasForm.Section] {
            var first = [CanvasForm.Row("Label", field: label), CanvasForm.Row("Host", field: host), CanvasForm.Row("Port", field: port),
                         shows.identityUser == nil ? CanvasForm.Row("Username", field: user) : CanvasForm.Row("Username", accessories: [identityUser], height: Self.pickerRow)]
            if shows.showsGroup { first.append(CanvasForm.Row("Group", accessories: [group], height: Self.pickerRow)) }
            var second: [CanvasForm.Row] = []
            if shows.showsIdentity { second.append(CanvasForm.Row("Identity", accessories: [identity], height: Self.pickerRow)) }
            if shows.identitySigns != nil { second.append(CanvasForm.Row("Signs In With", accessories: [identitySigns], height: Self.pickerRow)) }
            if shows.showsLogin { second.append(CanvasForm.Row("Log in with", accessories: [login, loginRoom])) }
            if shows.showsKeys { second.append(CanvasForm.Row("SSH Key", accessories: [key], height: Self.pickerRow)) }
            if shows.showsKeyFile { second += [CanvasForm.Row("Key file", accessories: [keyFile]), CanvasForm.Row("Passphrase", field: passphrase)] }
            if shows.showsPassword { second.append(CanvasForm.Row("Password", field: password)) }
            // Why the key file could not be read, under its rows, as HostEditor's warning.
            return [CanvasForm.Section(rows: first)]
                + (second.isEmpty ? [] : [CanvasForm.Section(footer: shows.keyProblem, footerSymbol: "exclamationmark.triangle", rows: second)])
        }

        /// Tab's way round, as the rows go, then Cancel and Save.
        func keyStops(_ shows: Shows, actions: [PillControl]) -> [CanvasKeyStop] {
            var stops: [CanvasKeyStop] = [.view(label), .view(host), .view(port)]
            if shows.identityUser == nil { stops.append(.view(user)) }
            if shows.showsGroup { stops.append(.control(group)) }
            if shows.showsIdentity { stops.append(.control(identity)) }
            if shows.showsLogin { stops.append(.control(login)) }
            if shows.showsKeys { stops.append(.control(key)) }
            if shows.showsKeyFile { stops += [.control(keyFile), .view(passphrase)] }
            if shows.showsPassword { stops.append(.view(password)) }
            return stops + actions.map { .control($0) }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var form: Binding<HostForm>
        let keyProblem: Binding<String?>
        var shows: Shows?
        var cancelling: () -> Void = {}
        var saving: () -> Void = {}
        weak var view: CardView?
        var root: CardRoot?
        weak var savePill: PillControl?
        lazy var controls = Controls(self)

        init(_ form: Binding<HostForm>, _ keyProblem: Binding<String?>) {
            (self.form, self.keyProblem) = (form, keyProblem)
            super.init()
            let controls = controls
            controls.login.onChange = { [weak self] index in self?.form.wrappedValue.useKey = index == 1 }
            controls.group.onChange = { [weak self] index in
                guard let self, let shows else { return }
                if index == 0 { form.wrappedValue.connection.folderID = nil }
                else if shows.groups.indices.contains(index - 1) { form.wrappedValue.connection.folderID = shows.groups[index - 1].id }
            }
            controls.identity.onChange = { [weak self] index in
                guard let self, let shows else { return }
                if index == 0 { form.wrappedValue.connection.identityID = nil }
                else if shows.identities.indices.contains(index - 1) { form.wrappedValue.connection.identityID = shows.identities[index - 1].id }
            }
            controls.key.onChange = { [weak self] index in
                guard let self, let shows else { return }
                if index == 0 { form.wrappedValue.keyID = nil }
                else if shows.keys.indices.contains(index - 1) { form.wrappedValue.keyID = shows.keys[index - 1].id }
            }
            controls.keyFile.onPress = { [weak self] in self?.chooseKey() }
        }

        /// What the model has, onto the fields that do not have the keys (one being typed in keeps its text). The secrets
        /// show only what was typed here: a stored one is never read back.
        func show(_ form: HostForm) {
            let c = controls
            for (field, text) in [(c.label, form.connection.name ?? ""), (c.host, form.host), (c.port, form.port.map(String.init) ?? ""),
                                  (c.user, form.connection.username), (c.password, form.password ?? ""), (c.passphrase, form.passphrase ?? "")]
                where field.currentEditor() == nil && field.stringValue != text {
                field.stringValue = text
            }
        }

        func update(_ shows: Shows) {
            controls.update(shows)
            root?.form.sections = controls.sections(shows)
            view?.keyStops = controls.keyStops(shows, actions: root?.actions ?? [])
            root?.note = shows.problem
            savePill?.enabled = shows.problem == nil
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            let text = field.stringValue, c = controls
            switch field {
            case c.label: form.wrappedValue.connection.name = text.isEmpty ? nil : text
            case c.host:
                form.wrappedValue.host = text // a pasted user@host:port goes to its three fields
                if form.wrappedValue.host != text {
                    field.stringValue = form.wrappedValue.host
                    c.user.stringValue = form.wrappedValue.connection.username
                    c.port.stringValue = form.wrappedValue.port.map(String.init) ?? ""
                }
            case c.port:
                form.wrappedValue.port = clampedDigits(text, 1...65535)
                let shown = form.wrappedValue.port.map(String.init) ?? ""
                if shown != text { field.stringValue = shown } // digits only, clamped, as HostEditor's field
            case c.user: form.wrappedValue.connection.username = text
            case c.password: form.wrappedValue.password = text // typed, kept even when cleared: "" is a choice
            case c.passphrase: form.wrappedValue.passphrase = text
            default: break
            }
        }

        /// Return and Escape in a field.
        func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): submit()
            case #selector(NSResponder.cancelOperation(_:)): cancelling()
            default: return false
            }
            return true
        }

        func submit() {
            guard shows?.problem == nil else { return }
            saving()
        }

        /// The system's open panel over the card, at ~/.ssh with hidden files shown; the file's text is read at once,
        /// as HostEditor reads it, and why it could not be is said under the rows.
        func chooseKey() {
            guard let window = view?.window else { return }
            let panel = NSOpenPanel()
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh")
            panel.showsHiddenFiles = true
            panel.canChooseDirectories = false
            panel.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    do {
                        self.form.wrappedValue.privateKey = try HostEditor.readKey(url)
                        self.form.wrappedValue.keyFileName = url.lastPathComponent
                        self.keyProblem.wrappedValue = nil
                    } catch {
                        self.keyProblem.wrappedValue = error.localizedDescription
                    }
                }
            }
        }
    }
}
