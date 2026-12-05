// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzModel
import SwiftUI

/// New host as a card on the canvas: the same rows (Label, Host, Port, Username, a Group while there are
/// groups; Log in with Password or Key, then the password, or the key file and its passphrase), the system's own text
/// fields over them (secure ones for the secrets), the problem at the Pills' left, Cancel and Connect. Return connects,
/// Escape cancels. A key file is chosen in the system's open panel, at ~/.ssh with hidden files shown.
struct NewHostCanvasView: View {
    @ViewState var form: NewHostForm
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @ViewState private var saving = false

    var body: some View {
        let groups = workspace.folders.filter { $0.objectType == .connection && $0.deletedAt == nil }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let shows = NewHostCard.Shows(groups: groups.map(\.name), groupIDs: groups.map(\.id), useKey: form.useKey, keyFile: form.keyFile,
                                      problem: form.host.isEmpty ? nil : form.problem, canConnect: form.problem == nil && !saving, saving: saving)
        NewHostCard(shows: shows, form: $form, cancel: { dismiss() }) {
            saving = true
            Task {
                await workspace.create(form)
                saving = false
            }
        }
        .frame(width: Theme.sheetWidth, height: NewHostCard.height(shows))
        .glassSheet()
    }
}

struct NewHostCard: NSViewRepresentable {
    struct Shows: Equatable {
        var groups: [String]
        var groupIDs: [String]
        var useKey: Bool
        var keyFile: URL?
        /// Why Connect is off, once a host is typed (`SheetActions`' problem).
        var problem: String?
        var canConnect: Bool
        var saving: Bool
    }

    let shows: Shows
    let form: Binding<NewHostForm>
    let cancel: () -> Void
    let connect: () -> Void

    /// As measured in new-host.png and new-host-key.png: the segments 141 wide; the key file's Pill 22 tall, its name in
    /// at most `Theme.fieldWidth - 24`.
    static let segmentsWidth: CGFloat = 141, keyPillHeight: CGFloat = 22, keyNameWidth = Theme.fieldWidth - 24

    /// The card's height: by which rows it has.
    static func height(_ shows: Shows) -> CGFloat {
        let fields = 4 * 36 + 3 + (shows.groups.isEmpty ? 0 : 1 + 37)
        let login = 37 + 1 + (shows.useKey ? 38 + 1 + 36 : 36) // the Key file row is 38: its Pill is 22 tall (`CanvasForm.controlHeight`)
        return CGFloat(60 + fields + 10 + login + 20) + CardRoot.pillHeight + CardRoot.edge
    }

    func makeCoordinator() -> Coordinator { Coordinator(form) }

    func makeNSView(context: Context) -> CardView {
        let view = CardView() ?? CardView(renderer: nil)!
        let coordinator = context.coordinator
        let fields = coordinator.fields
        for field in fields.all { view.addSubview(field) }
        let root = CardRoot(form: CanvasForm(coordinator.sections(shows)))
        root.title = "New host"
        let cancel = PillControl("Cancel", font: CardRoot.cancelFont) { [weak coordinator] in coordinator?.cancelling() }
        let connect = PillControl("Connect", font: CardRoot.actionFont, prominent: true) { [weak coordinator] in coordinator?.submit() }
        root.setActions([cancel, connect])
        view.root = root
        view.firstField = fields.label
        view.onDefaultAction = { [weak coordinator] in coordinator?.submit() }
        view.onCancelAction = { [weak coordinator] in coordinator?.cancelling() }
        (coordinator.view, coordinator.root, coordinator.connectPill) = (view, root, connect)
        coordinator.show(form.wrappedValue)
        return view
    }

    func updateNSView(_ view: CardView, context: Context) {
        let coordinator = context.coordinator
        (coordinator.form, coordinator.cancelling, coordinator.connecting) = (form, cancel, connect)
        coordinator.show(form.wrappedValue)
        guard shows != coordinator.shows else { return }
        let rows = shows.groups != coordinator.shows?.groups || shows.useKey != coordinator.shows?.useKey
            || shows.keyFile != coordinator.shows?.keyFile
        coordinator.shows = shows
        coordinator.update(shows, rows: rows)
        view.needsLayout = true
        view.setNeedsFrame()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CardView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    /// The fields over the rows: the system's, the secrets' secure.
    @MainActor final class Fields {
        let label, host, port, user, password, passphrase: NSTextField

        init(_ delegate: NSTextFieldDelegate) {
            label = cardField("Label", prompt: "My Server (optional)", delegate: delegate)
            host = cardField("Host", prompt: "192.168.1.1", delegate: delegate)
            port = cardField("Port", prompt: "22", delegate: delegate)
            user = cardField("Username", prompt: "root", delegate: delegate)
            password = cardField("Password", prompt: "Asked later if empty", secure: true, delegate: delegate)
            passphrase = cardField("Passphrase", prompt: "If the key has one", secure: true, delegate: delegate)
        }

        var all: [NSTextField] { [label, host, port, user, password, passphrase] }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var form: Binding<NewHostForm>
        var shows: Shows?
        var cancelling: () -> Void = {}
        var connecting: () -> Void = {}
        weak var view: CardView?
        var root: CardRoot?
        weak var connectPill: PillControl?
        lazy var fields = Fields(self)
        let group = CanvasPopUp([.title("None")])
        let login = CanvasSegmented(["Password", "Key"])
        /// SwiftUI centred the 141 segments in a frame of `Theme.fieldWidth`: the room it left at their right.
        let loginRoom = CanvasGap(width: (Theme.fieldWidth - NewHostCard.segmentsWidth) / 2)
        let key = PillControl("Choose…", font: ControlLook.font, height: NewHostCard.keyPillHeight)

        init(_ form: Binding<NewHostForm>) {
            self.form = form
            super.init()
            login.width = NewHostCard.segmentsWidth
            login.label = "Log in with"
            group.label = "Group"
            key.label = "Key file"
            login.onChange = { [weak self] index in self?.form.wrappedValue.useKey = index == 1 }
            group.onChange = { [weak self] index in
                guard let self, let ids = shows?.groupIDs else { return }
                form.wrappedValue.groupID = index == 0 ? nil : ids[index - 1]
            }
            key.onPress = { [weak self] in self?.chooseKey() }
        }

        /// The rows, in the order the SwiftUI form had them.
        func sections(_ shows: Shows) -> [CanvasForm.Section] {
            var first = [CanvasForm.Row("Label", field: fields.label), CanvasForm.Row("Host", field: fields.host),
                         CanvasForm.Row("Port", field: fields.port), CanvasForm.Row("Username", field: fields.user)]
            if !shows.groups.isEmpty { first.append(CanvasForm.Row("Group", accessories: [group])) }
            var second = [CanvasForm.Row("Log in with", accessories: [login, loginRoom])]
            second += shows.useKey ? [CanvasForm.Row("Key file", accessories: [key]), CanvasForm.Row("Passphrase", field: fields.passphrase)]
                : [CanvasForm.Row("Password", field: fields.password)]
            return [CanvasForm.Section(rows: first), CanvasForm.Section(rows: second)]
        }

        /// What the model has, onto the fields and controls that do not have the keys (one being typed in keeps its text).
        func show(_ form: NewHostForm) {
            for (field, text) in [(fields.label, form.label), (fields.host, form.host), (fields.port, form.port), (fields.user, form.user),
                                  (fields.password, form.password), (fields.passphrase, form.passphrase)]
                where field.currentEditor() == nil && field.stringValue != text {
                field.stringValue = text
            }
            login.selectedIndex = form.useKey ? 1 : 0
            group.selectedIndex = form.groupID.flatMap { id in shows?.groupIDs.firstIndex(of: id).map { $0 + 1 } } ?? 0
        }

        func update(_ shows: Shows, rows: Bool) {
            if rows {
                group.items = [.title("None")] + shows.groups.map { .title($0) }
                key.title = shows.keyFile.map { Self.middle($0.lastPathComponent, NewHostCard.keyNameWidth) } ?? "Choose…"
                key.toolTip = shows.keyFile?.path(percentEncoded: false) ?? "Choose a private key, such as ~/.ssh/id_ed25519"
                root?.form.sections = sections(shows)
                // A field of no row is not over the card.
                fields.password.isHidden = shows.useKey
                fields.passphrase.isHidden = !shows.useKey
                view?.keyStops = keyStops(shows)
            }
            root?.note = shows.problem
            connectPill?.enabled = shows.canConnect
            for field in fields.all { field.isEnabled = !shows.saving }
            for control in [group, login, key] as [CanvasControl] { control.enabled = !shows.saving }
        }

        /// Tab's way round: the fields, the group, the way to log in, the key, the secret, Cancel and Connect.
        private func keyStops(_ shows: Shows) -> [CanvasKeyStop] {
            var stops: [CanvasKeyStop] = [.view(fields.label), .view(fields.host), .view(fields.port), .view(fields.user)]
            if !shows.groups.isEmpty { stops.append(.control(group)) }
            stops.append(.control(login))
            stops += shows.useKey ? [.control(key), .view(fields.passphrase)] : [.view(fields.password)]
            if let actions = root?.actions { stops += actions.map { .control($0) } }
            return stops
        }

        /// `text` cut in its middle to `width` points of the Pill's font, as `.truncationMode(.middle)` cut it.
        static func middle(_ text: String, _ width: CGFloat) -> String {
            let attributes: [NSAttributedString.Key: Any] = [.font: ControlLook.font]
            guard (text as NSString).size(withAttributes: attributes).width > width else { return text }
            var keep = text.count
            while keep > 2 {
                keep -= 1
                let head = text.prefix((keep + 1) / 2), tail = text.suffix(keep / 2), cut = head + "…" + tail
                if (cut as NSString).size(withAttributes: attributes).width <= width { return String(cut) }
            }
            return "…"
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            let text = field.stringValue
            switch field {
            case fields.label: form.wrappedValue.label = text
            case fields.host:
                form.wrappedValue.host = text
                form.wrappedValue.spreadAddress() // a pasted user@host:port goes to its three fields
                if form.wrappedValue.host != text {
                    field.stringValue = form.wrappedValue.host
                    fields.user.stringValue = form.wrappedValue.user
                    fields.port.stringValue = form.wrappedValue.port
                }
            case fields.port: form.wrappedValue.port = text
            case fields.user: form.wrappedValue.user = text
            case fields.password: form.wrappedValue.password = text
            case fields.passphrase: form.wrappedValue.passphrase = text
            default: break
            }
        }

        /// Return and Escape in a field (a field editor takes Escape for completion before the chain would bring it here).
        func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): submit()
            case #selector(NSResponder.cancelOperation(_:)): cancelling()
            default: return false
            }
            return true
        }

        func submit() {
            guard shows?.canConnect == true else { return }
            connecting()
        }

        /// The system's open panel over the card, where keys live (a hidden folder), hidden files shown.
        func chooseKey() {
            guard let window = view?.window else { return }
            let panel = NSOpenPanel()
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh")
            panel.showsHiddenFiles = true
            panel.canChooseDirectories = false
            panel.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                MainActor.assumeIsolated { self?.form.wrappedValue.keyFile = url }
            }
        }
    }
}
