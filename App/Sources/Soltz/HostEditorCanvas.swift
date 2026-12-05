// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzHostsUI
import SoltzModel
import SwiftUI

/// Edit host for every kind but SSH as a card on the canvas: HostEditor's full form (its Type, Label, the kind's own
/// rows, Tags, Group; a serial port's settings and session; FTP's and WebDAV's credentials, WebDAV's proxy; Notes),
/// 520 wide and scrolling between the title and the Pills where it is taller than the window lets it be. The system's
/// text fields lie over its rows, secure for the secrets (never read back: "Unchanged"), and Notes is a text view of
/// its own. A type changed to SSH is New host's rows (`EditHostCard`), as HostEditor's compact form was.
struct HostEditorCard: NSViewRepresentable {
    typealias Choice = EditHostCard.Shows.Choice

    /// What the card shows of the form: which rows, and what its controls have chosen.
    struct Shows: Equatable {
        var type: ConnectionType
        var types: [ConnectionType]
        var labelPrompt: String
        var detectedPorts: [String]
        /// Of `HostForm.baudRates` and Custom (the last).
        var baudIndex: Int
        var customBaud: Bool
        var webdavWarning: String?
        var portPrompt: String
        var webSecure: Bool
        /// The identity's own username, shown in place of the field.
        var identityUser: String?
        var groups: [Choice]
        var groupID: String?
        var dataBits: [UInt8], dataBit: UInt8
        var stopBits: [UInt8], stopBit: UInt8
        var parities: [SerialParity], parity: SerialParity
        var flows: [SerialFlowControl], flow: SerialFlowControl
        var autoReconnect: Bool
        var preSnippet: Bool, postSnippet: Bool, askVars: Bool
        var encoding: String?
        var secretPrompt: String
        var ftpSecure: Bool, anonymous: Bool
        var proxyModes: [ProxyMode], proxyMode: ProxyMode?
        var proxyCustom: Bool
        var proxyWarning: String?
        var proxyPortPrompt: String
        var problem: String?

        @MainActor init(_ form: HostForm, workspace: Workspace, detectedPorts: [String]) {
            let c = form.connection
            type = form.type
            types = HostEditor.options(HostForm.types, current: form.type)
            labelPrompt = form.type == .serial ? "My Device (optional)" : "My Server (optional)"
            self.detectedPorts = detectedPorts
            customBaud = form.customBaud
            baudIndex = form.baudPreset.flatMap { HostForm.baudRates.firstIndex(of: $0) } ?? HostForm.baudRates.count
            webdavWarning = form.webdavWarning
            portPrompt = form.portPrompt
            webSecure = form.webSecure
            identityUser = workspace.identities.first { $0.id == c.identityID && $0.deletedAt == nil }?.username
            groups = HostRules.folderChoices(workspace.folders, vaultID: c.vaultID).map { Choice(id: $0.id, label: $0.label) }
            groupID = c.folderID
            (dataBits, dataBit) = (HostEditor.options([5, 6, 7, 8], current: c.serialDataBits), c.serialDataBits ?? 8)
            (stopBits, stopBit) = (HostEditor.options([1, 2], current: c.serialStopBits), c.serialStopBits ?? 1)
            (parities, parity) = (HostEditor.options([.none, .even, .odd], current: c.serialParity), c.serialParity ?? SerialParity.none)
            (flows, flow) = (HostEditor.options([.none, .xonXoff, .rtsCts], current: c.serialFlowControl), c.serialFlowControl ?? SerialFlowControl.none)
            autoReconnect = c.serialAutoReconnect ?? true
            (preSnippet, postSnippet, askVars) = (c.preSnippetID != nil, c.postSnippetID != nil, c.askVarsEachTime)
            encoding = c.terminalEncoding
            secretPrompt = form.isNew ? "Optional" : "Unchanged"
            (ftpSecure, anonymous) = (c.ftpSecure, form.anonymous)
            (proxyModes, proxyMode) = (HostEditor.options(HostForm.proxyModes, current: form.proxyMode), form.proxyMode)
            proxyCustom = form.proxyIsCustom
            proxyWarning = form.proxyWarning
            proxyPortPrompt = String(HostForm.defaultProxyPort(form.proxyMode))
            problem = form.missingRequired
        }

        var hasUsername: Bool { [.ssh, .ftp, .webdav].contains(type) }
        var isHostAndPort: Bool { type != .serial && type != .webdav }
    }

    let shows: Shows
    let form: Binding<HostForm>
    let cancel: () -> Void
    let save: () -> Void

    /// HostEditor's least width (`minWidth: 520`), which the sheet took.
    static let width: CGFloat = 520
    /// The Form's room over its first section and under its last, inside what scrolls; Notes' box 80 tall and 10 in.
    static let notesHeight: CGFloat = 80, notesInset: CGFloat = 10
    /// From the Form's bottom to the Pills (`.padding(.top, 12)`), and the window's height the sheet leaves free
    /// (edit-host-full.png: 655 of 736).
    static let actionsGap: CGFloat = 12, windowRoom: CGFloat = 81

    /// The card's height: its rows whole, or the window's less its margins where they are taller.
    @MainActor static func height(_ shows: Shows) -> CGFloat {
        let controls = Controls.measuring
        controls.update(shows)
        let root = CardRoot(form: CanvasForm(controls.layout(shows).sections), scrolls: true)
        root.actionsGap = actionsGap
        let whole = root.height(forWidth: width)
        // The window the card is a sheet of: once the sheet is key, `keyWindow` is the sheet itself, and each change of the
        // form shrank the card by the margin again.
        let window = (NSApp.keyWindow.map { $0.sheetParent ?? $0 } ?? NSApp.mainWindow)?.frame.height ?? Theme.window.height
        return min(whole, max(window - windowRoom, 300))
    }

    func makeCoordinator() -> Coordinator { Coordinator(form) }

    func makeNSView(context: Context) -> CardView {
        let view = CardView() ?? CardView(renderer: nil)!
        let coordinator = context.coordinator
        let controls = coordinator.controls
        let root = CardRoot(form: CanvasForm(), scrolls: true)
        root.title = "Edit host"
        root.actionsGap = Self.actionsGap
        if let scroller = root.scroller {
            view.addSubview(scroller.fields)
            for field in controls.fields { scroller.fields.addSubview(field) }
            scroller.fields.addSubview(controls.notes)
            scroller.placed = { [weak controls, weak view] in
                guard let controls, let view, let superview = controls.notes.superview else { return }
                controls.notes.frame = view.convert(controls.notesBox.frame, to: superview) // over its box, as the row moves
            }
        }
        let cancel = PillControl("Cancel", font: CardRoot.cancelFont) { [weak coordinator] in coordinator?.cancelling() }
        let save = PillControl("Save", font: CardRoot.actionFont, prominent: true) { [weak coordinator] in coordinator?.submit() }
        root.setActions([cancel, save])
        view.root = root
        view.firstField = controls.label
        view.onCancelAction = { [weak coordinator] in coordinator?.cancelling() }
        view.onFocusMoved = { [weak coordinator] in coordinator?.focusMoved() }
        (coordinator.view, coordinator.root, coordinator.savePill) = (view, root, save)
        coordinator.focusMoved() // Return saves until Notes has the keys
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

    /// The fields and controls of every row the form can have, and which rows there are.
    @MainActor final class Controls {
        /// One to measure the card's height with, never on screen.
        static let measuring = Controls(nil)

        let label, serialPort, customBaud, serverURL, host, port, user, tags, preCommand, postCommand: NSTextField
        let password, proxyHost, proxyPort, proxyUser, proxyPassword: NSTextField
        let type = CanvasPopUp([]), baud = CanvasPopUp([]), group = CanvasPopUp([])
        let ports: CanvasPullDown
        let https = CanvasToggle(), autoReconnect = CanvasToggle(), askVars = CanvasToggle(), ftps = CanvasToggle(), anonymous = CanvasToggle()
        let identityUser = CanvasLabel("", secondary: true)
        let dataBits = CanvasSegmented([]), stopBits = CanvasSegmented([])
        let parity = CanvasPopUp([]), flow = CanvasPopUp([]), encoding = CanvasPopUp([]), proxy = CanvasPopUp([])
        let preInline = CanvasButton("Use Inline Command"), postInline = CanvasButton("Use Inline Command")
        let webdavWarning = CanvasWarning(), proxyWarning = CanvasWarning()
        /// Notes: a text view in its own scroll view, over a box drawn on the card.
        let notes: NSScrollView
        let notesBox = CanvasBox(height: HostEditorCard.notesHeight)
        var notesText: NSTextView { notes.documentView as! NSTextView } // swiftlint:disable:this force_cast

        /// The encoding pop-up's items and the value of each title among them (UTF-8, the first, is none).
        let encodingValues: [Int: String]
        let encodingItems: [CanvasPopUp.Item]

        init(_ delegate: (NSTextFieldDelegate & NSTextViewDelegate)?) {
            label = cardField("Label", prompt: "My Server (optional)", delegate: delegate)
            serialPort = cardField("Serial Port", prompt: "/dev/cu.usbserial", delegate: delegate)
            customBaud = cardField("Custom Baud Rate", prompt: "115200", delegate: delegate)
            serverURL = cardField("Server URL", prompt: "https://cloud.example.com/remote.php/dav/files/me/", delegate: delegate)
            host = cardField("Host", prompt: "192.168.1.1", delegate: delegate)
            port = cardField("Port", prompt: "21", delegate: delegate)
            user = cardField("Username", prompt: "", delegate: delegate)
            tags = cardField("Tags", prompt: "Comma-separated", delegate: delegate)
            preCommand = cardField("Pre-Command", prompt: "Session pre-command", delegate: delegate)
            postCommand = cardField("Post-Command", prompt: "Session post-command", delegate: delegate)
            password = cardField("Password", prompt: "Unchanged", secure: true, delegate: delegate)
            proxyHost = cardField("Proxy Host", prompt: "proxy.example.com", delegate: delegate)
            proxyPort = cardField("Proxy Port", prompt: "443", delegate: delegate)
            proxyUser = cardField("Proxy Username", prompt: "Optional", delegate: delegate)
            proxyPassword = cardField("Proxy Password", prompt: "Unchanged", secure: true, delegate: delegate)
            ports = CanvasPullDown("Detected Ports") { nil }
            (type.label, baud.label, group.label, ports.label) = ("Type", "Baud Rate", "Group", "Detected Ports")
            autoReconnect.toolTip = "Reopen the port automatically after a drop. Turn this off for boards you reflash."
            (preInline.label, postInline.label) = ("Pre-Command: Use Inline Command", "Post-Command: Use Inline Command")

            var items: [CanvasPopUp.Item] = [.title("UTF-8 (default)")], values: [Int: String] = [:]
            for group in HostEditor.encodings {
                items.append(.header(group.group))
                for option in group.options {
                    values[items.count] = option.value
                    items.append(.title(option.title))
                }
            }
            (encodingItems, encodingValues) = (items, values)

            notes = NSScrollView()
            let made = NotesTextView(frame: CGRect(x: 0, y: 0, width: 400, height: HostEditorCard.notesHeight))
            (made.isVerticallyResizable, made.isHorizontallyResizable, made.autoresizingMask) = (true, false, [.width])
            made.minSize = .zero
            made.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            made.textContainer?.widthTracksTextView = true
            made.textContainer?.containerSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
            notes.documentView = made
            notes.drawsBackground = false
            notes.borderType = .noBorder
            notes.hasVerticalScroller = true
            notes.autohidesScrollers = true
            notes.verticalScrollElasticity = .none // a scroll it has no room for goes on to the card's
            notes.clipsToBounds = true
            let text = notesText
            text.isRichText = false
            text.allowsUndo = true
            text.drawsBackground = false
            text.font = ControlLook.font
            text.textColor = .labelColor
            text.textContainerInset = NSSize(width: 0, height: 4)
            text.isAutomaticQuoteSubstitutionEnabled = false
            text.isAutomaticDashSubstitutionEnabled = false
            text.setAccessibilityLabel("Notes")
            text.delegate = delegate
        }

        var fields: [NSTextField] {
            [label, serialPort, customBaud, serverURL, host, port, user, tags, preCommand, postCommand, password, proxyHost, proxyPort,
             proxyUser, proxyPassword]
        }

        /// HostEditor's pickers and values are rows as tall as its fields (edit-host-full.png: Type 100–136).
        static let pickerRow: CGFloat = 36

        func update(_ shows: Shows) {
            type.items = shows.types.map { .title(HostEditor.title($0)) }
            type.selectedIndex = shows.types.firstIndex(of: shows.type) ?? 0
            label.placeholderString = shows.labelPrompt
            baud.items = HostForm.baudRates.map { .title($0.formatted()) } + [.title("Custom")]
            baud.selectedIndex = shows.baudIndex
            port.placeholderString = shows.portPrompt
            https.isOn = shows.webSecure
            identityUser.text = shows.identityUser ?? ""
            group.items = EditHostCard.Shows.titles(shows.groups, current: shows.groupID, missing: "Missing Group").map { .title($0) }
            group.selectedIndex = EditHostCard.Shows.index(shows.groups, current: shows.groupID)
            dataBits.segments = shows.dataBits.map { "\($0)" }
            dataBits.selectedIndex = shows.dataBits.firstIndex(of: shows.dataBit) ?? 0
            stopBits.segments = shows.stopBits.map { "\($0)" }
            stopBits.selectedIndex = shows.stopBits.firstIndex(of: shows.stopBit) ?? 0
            parity.items = shows.parities.map { .title(HostEditor.title($0)) }
            parity.selectedIndex = shows.parities.firstIndex(of: shows.parity) ?? 0
            flow.items = shows.flows.map { .title(HostEditor.title($0)) }
            flow.selectedIndex = shows.flows.firstIndex(of: shows.flow) ?? 0
            autoReconnect.isOn = shows.autoReconnect
            askVars.isOn = shows.askVars
            let known = shows.encoding.flatMap { value in encodingValues.first { $0.value == value }?.key }
            encoding.items = encodingItems + (shows.encoding != nil && known == nil ? [.title(shows.encoding ?? "")] : [])
            encoding.selectedIndex = shows.encoding == nil ? 0 : known ?? encodingItems.count
            for field in [password, proxyPassword] { field.placeholderString = shows.secretPrompt }
            ftps.isOn = shows.ftpSecure
            anonymous.isOn = shows.anonymous
            proxy.items = [.title("Inherit from Settings")] + shows.proxyModes.map { .title(HostEditor.title($0)) }
            proxy.selectedIndex = shows.proxyMode.flatMap { shows.proxyModes.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            proxyPort.placeholderString = shows.proxyPortPrompt
            webdavWarning.text = shows.webdavWarning ?? ""
            proxyWarning.text = shows.proxyWarning ?? ""
        }

        /// HostEditor's sections for the kind, and Tab's way through them, then Cancel and Save.
        func layout(_ shows: Shows, actions: [PillControl] = []) -> (sections: [CanvasForm.Section], stops: [CanvasKeyStop], fields: [NSView]) {
            var stops: [CanvasKeyStop] = [], shown: [NSView] = []
            func field(_ title: String, _ field: NSTextField) -> CanvasForm.Row {
                stops.append(.view(field))
                shown.append(field)
                return CanvasForm.Row(title, field: field)
            }
            func control(_ title: String?, _ control: CanvasControl, height: CGFloat? = nil) -> CanvasForm.Row {
                if control.acceptsFocus { stops.append(.control(control)) }
                return CanvasForm.Row(title, accessories: [control], height: height)
            }
            func warning(_ warning: CanvasWarning) -> CanvasForm.Row {
                warning.width = (HostEditorCard.width - 2 * CardRoot.formInset) - 2 * 10
                return CanvasForm.Row(nil, accessories: [warning])
            }

            var general = [control("Type", type, height: Self.pickerRow), field("Label", label)]
            switch shows.type {
            case .serial:
                general.append(field("Serial Port", serialPort))
                if !shows.detectedPorts.isEmpty { general.append(control(nil, ports)) }
                general.append(control("Baud Rate", baud, height: Self.pickerRow))
                if shows.customBaud { general.append(field("Custom Baud Rate", customBaud)) }
            case .webdav:
                general.append(field("Server URL", serverURL))
                if shows.webdavWarning != nil { general.append(warning(webdavWarning)) }
            default:
                general += [field("Host", host), field("Port", port)]
                if shows.type == .web { general.append(control("Use HTTPS", https)) }
            }
            if shows.hasUsername {
                general.append(shows.identityUser == nil ? field("Username", user) : CanvasForm.Row("Username", accessories: [identityUser], height: Self.pickerRow))
            }
            general += [field("Tags", tags), control("Group", group, height: Self.pickerRow)]
            var sections = [CanvasForm.Section(rows: general)]

            switch shows.type {
            case .serial:
                sections.append(CanvasForm.Section(header: "Serial", rows: [
                    control("Data Bits", dataBits), control("Stop Bits", stopBits), control("Parity", parity, height: Self.pickerRow),
                    control("Flow Control", flow, height: Self.pickerRow), control("Auto-Reconnect", autoReconnect),
                ]))
                var session = [shows.preSnippet ? control("Pre-Command", preInline) : field("Pre-Command", preCommand),
                               shows.postSnippet ? control("Post-Command", postInline) : field("Post-Command", postCommand)]
                if shows.preSnippet || shows.postSnippet { session.append(control("Ask for Variables Each Time", askVars)) }
                session.append(control("Encoding", encoding, height: Self.pickerRow))
                sections.append(CanvasForm.Section(header: "Session", footer: "Commands run in the session after it opens, and when the tab closes.",
                                                   rows: session))
            case .ftp, .webdav:
                var credentials = [field("Password", password)]
                if shows.type == .ftp { credentials += [control("Explicit FTPS (AUTH TLS)", ftps), control("Anonymous Login", anonymous)] }
                sections.append(CanvasForm.Section(header: "Credentials", rows: credentials))
                if shows.type == .webdav {
                    var proxyRows = [control("Proxy", proxy, height: Self.pickerRow)]
                    if shows.proxyCustom {
                        proxyRows.append(field("Proxy Host", proxyHost))
                        if shows.proxyWarning != nil { proxyRows.append(warning(proxyWarning)) }
                        proxyRows += [field("Proxy Port", proxyPort), field("Proxy Username", proxyUser), field("Proxy Password", proxyPassword)]
                    }
                    sections.append(CanvasForm.Section(header: "Proxy", rows: proxyRows))
                }
            default:
                break
            }
            notesBox.width = (HostEditorCard.width - 2 * CardRoot.formInset) - 2 * HostEditorCard.notesInset
            sections.append(CanvasForm.Section(header: "Notes", rows: [
                CanvasForm.Row(nil, accessories: [notesBox], height: HostEditorCard.notesHeight + 2 * HostEditorCard.notesInset),
            ]))
            stops.append(.view(notesText))
            shown.append(notes)
            return (sections, stops + actions.map { .control($0) }, shown)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
        var form: Binding<HostForm>
        var shows: Shows?
        var cancelling: () -> Void = {}
        var saving: () -> Void = {}
        weak var view: CardView?
        var root: CardRoot?
        weak var savePill: PillControl?
        lazy var controls = Controls(self)

        init(_ form: Binding<HostForm>) {
            self.form = form
            super.init()
            let c = controls
            c.type.onChange = { [weak self] index in
                guard let self, let shows, shows.types.indices.contains(index) else { return }
                self.form.wrappedValue.type = shows.types[index]
            }
            c.baud.onChange = { [weak self] index in
                self?.form.wrappedValue.baudPreset = HostForm.baudRates.indices.contains(index) ? HostForm.baudRates[index] : nil
            }
            c.ports.menu = { [weak self] in
                guard let self, let shows else { return nil }
                let menu = NSMenu()
                for port in shows.detectedPorts {
                    menu.addItem(CanvasMenuItem(port) { [weak self] in self?.form.wrappedValue.connection.serialPort = port })
                }
                return menu
            }
            c.https.onChange = { [weak self] on in self?.form.wrappedValue.webSecure = on }
            c.group.onChange = { [weak self] index in
                guard let self, let shows else { return }
                if index == 0 { self.form.wrappedValue.connection.folderID = nil }
                else if shows.groups.indices.contains(index - 1) { self.form.wrappedValue.connection.folderID = shows.groups[index - 1].id }
            }
            c.dataBits.onChange = { [weak self] index in
                guard let self, let shows, shows.dataBits.indices.contains(index) else { return }
                self.form.wrappedValue.connection.serialDataBits = shows.dataBits[index]
            }
            c.stopBits.onChange = { [weak self] index in
                guard let self, let shows, shows.stopBits.indices.contains(index) else { return }
                self.form.wrappedValue.connection.serialStopBits = shows.stopBits[index]
            }
            c.parity.onChange = { [weak self] index in
                guard let self, let shows, shows.parities.indices.contains(index) else { return }
                self.form.wrappedValue.connection.serialParity = shows.parities[index]
            }
            c.flow.onChange = { [weak self] index in
                guard let self, let shows, shows.flows.indices.contains(index) else { return }
                self.form.wrappedValue.connection.serialFlowControl = shows.flows[index]
            }
            c.autoReconnect.onChange = { [weak self] on in self?.form.wrappedValue.connection.serialAutoReconnect = on }
            c.preInline.onPress = { [weak self] in self?.form.wrappedValue.connection.preSnippetID = nil }
            c.postInline.onPress = { [weak self] in self?.form.wrappedValue.connection.postSnippetID = nil }
            c.askVars.onChange = { [weak self] on in self?.form.wrappedValue.connection.askVarsEachTime = on }
            c.encoding.onChange = { [weak self] index in
                guard let self else { return }
                if index == 0 { form.wrappedValue.connection.terminalEncoding = nil }
                else if let value = controls.encodingValues[index] { form.wrappedValue.connection.terminalEncoding = value }
            }
            c.ftps.onChange = { [weak self] on in self?.form.wrappedValue.connection.ftpSecure = on }
            c.anonymous.onChange = { [weak self] on in self?.form.wrappedValue.anonymous = on }
            c.proxy.onChange = { [weak self] index in
                guard let self, let shows else { return }
                if index == 0 { form.wrappedValue.proxyMode = nil }
                else if shows.proxyModes.indices.contains(index - 1) { form.wrappedValue.proxyMode = shows.proxyModes[index - 1] }
            }
        }

        /// What the model has, onto the fields that do not have the keys (one being typed in keeps its text). The secrets
        /// show only what was typed here: a stored one is never read back.
        func show(_ form: HostForm) {
            let c = controls, k = form.connection
            let texts: [(NSTextField, String)] = [
                (c.label, k.name ?? ""), (c.serialPort, k.serialPort ?? ""), (c.customBaud, k.serialBaud.map(String.init) ?? ""),
                (c.serverURL, form.webdavURL), (c.host, form.host), (c.port, form.port.map(String.init) ?? ""), (c.user, k.username),
                (c.tags, form.tagsText), (c.preCommand, k.preCommand ?? ""), (c.postCommand, k.postCommand ?? ""), (c.password, form.password ?? ""),
                (c.proxyHost, form.proxy.host ?? ""), (c.proxyPort, form.proxy.port.map(String.init) ?? ""), (c.proxyUser, form.proxy.username ?? ""),
                (c.proxyPassword, form.proxyPassword ?? ""),
            ]
            for (field, text) in texts where field.currentEditor() == nil && field.stringValue != text { field.stringValue = text }
            if c.notesText.window?.firstResponder !== c.notesText, c.notesText.string != (k.notes ?? "") { c.notesText.string = k.notes ?? "" }
        }

        func update(_ shows: Shows) {
            controls.update(shows)
            let laid = controls.layout(shows, actions: root?.actions ?? [])
            root?.form.sections = laid.sections
            view?.keyStops = laid.stops
            let shown = Set(laid.fields.map(ObjectIdentifier.init))
            for field in controls.fields as [NSView] + [controls.notes] { field.isHidden = !shown.contains(ObjectIdentifier(field)) } // no row, not over the card
            root?.note = shows.problem
            savePill?.enabled = shows.problem == nil
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            let text = field.stringValue, c = controls
            func orNil(_ text: String) -> String? { text.isEmpty ? nil : text }
            switch field {
            case c.label: form.wrappedValue.connection.name = orNil(text)
            case c.serialPort: form.wrappedValue.connection.serialPort = orNil(text)
            case c.customBaud:
                form.wrappedValue.connection.serialBaud = clampedDigits(text, 1...UInt32.max)
                digitsOnly(field, form.wrappedValue.connection.serialBaud)
            case c.serverURL: form.wrappedValue.webdavURL = text
            case c.host: form.wrappedValue.host = text
            case c.port:
                form.wrappedValue.port = clampedDigits(text, 1...65535)
                digitsOnly(field, form.wrappedValue.port)
            case c.user: form.wrappedValue.connection.username = text
            case c.tags: form.wrappedValue.tagsText = text
            case c.preCommand: form.wrappedValue.connection.preCommand = orNil(text)
            case c.postCommand: form.wrappedValue.connection.postCommand = orNil(text)
            case c.password: form.wrappedValue.password = text // typed, kept even when cleared: "" is a choice
            case c.proxyHost: form.wrappedValue.proxy.host = orNil(text)
            case c.proxyPort:
                form.wrappedValue.proxy.port = clampedDigits(text, 1...65535)
                digitsOnly(field, form.wrappedValue.proxy.port)
            case c.proxyUser: form.wrappedValue.proxy.username = orNil(text)
            case c.proxyPassword: form.wrappedValue.proxyPassword = text
            default: break
            }
        }

        /// A numeric field shows its digits only, clamped, as HostEditor's `digits` binding did.
        private func digitsOnly<T: BinaryInteger>(_ field: NSTextField, _ value: T?) {
            let shown = value.map { String($0) } ?? ""
            if shown != field.stringValue { field.stringValue = shown }
        }

        func textDidChange(_ note: Notification) {
            guard (note.object as? NSTextView) === controls.notesText else { return }
            let text = controls.notesText.string
            form.wrappedValue.connection.notes = text.isEmpty ? nil : text
        }

        /// Return and Escape in a field (Notes keeps its Return: a new line).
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

        /// The field or control with the keys brought into sight; Return is Save's except in Notes, where it is a line's end.
        func focusMoved() {
            guard let view, let scroller = root?.scroller else { return }
            let notes = view.window?.firstResponder === controls.notesText
            view.onDefaultAction = notes ? nil : { [weak self] in self?.submit() }
            if let control = view.focusedControl {
                scroller.reveal(control.frame)
            } else if let responder = view.window?.firstResponder as? NSView, responder !== view,
                      let field = (controls.fields as [NSView] + [controls.notes]).first(where: { responder === $0 || responder.isDescendant(of: $0)
                          || ((responder as? NSTextView)?.delegate as? NSView) === $0 }), field.superview != nil {
                scroller.reveal(view.convert(field.frame, from: field.superview))
            }
        }
    }
}

/// Notes' text view: tells its card as it takes the keys and as it lets them go (`CardView.onFocusMoved`), so the form
/// scrolls to it and Return is its own while it has them.
final class NotesTextView: NSTextView {
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { tellCard(of: self) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { tellCard(of: self) }
        return resigned
    }
}

/// A warning in a form's row (HostEditor's `warning`): the yellow triangle, then its words, wrapping in the row.
@MainActor
final class CanvasWarning: CanvasControl {
    var text = "" { didSet { if text != oldValue { valueChanged() } } }
    private static let room: CGFloat = 20

    private var laid: TextLayout {
        TextLayout(text, font: ControlLook.font, width: max((width ?? 400) - Self.room, 1), maxLines: 0)
    }

    override var intrinsicSize: CGSize { CGSize(width: width ?? 400, height: max(laid.size.height, 16)) }
    override var acceptsFocus: Bool { false }

    override func paint(_ scene: inout SoltzCanvas.Scene, _ context: PaintContext) {
        let text = laid, top = (frame.midY - text.size.height / 2).rounded(.down)
        let mid = top + text.firstBaseline - ControlLook.font.capHeight / 2 // on the first line, as a Label's icon
        scene.symbol("exclamationmark.triangle.fill", center: CGPoint(x: frame.minX + 7, y: mid), size: ControlLook.font.pointSize,
                     color: context.color(.systemYellow), cache: context.cache, scale: context.scale)
        scene.text(text, at: CGPoint(x: frame.minX + Self.room, y: top), cache: context.cache, scale: context.scale, appearance: context.appearance)
    }

    override var accessibilityTitle: String { text }

    override func accessibilityElement(in view: NSView) -> CanvasAccessibilityElement? {
        CanvasAccessibilityElement(view: view, frame: accessibilityFrame(in: view), role: .staticText, label: "Warning: \(text)", press: nil)
    }
}

/// A box of the quaternary fill in a form's row, for a view laid over it (Notes' text, as `.fill.quaternary` behind
/// the TextEditor): 6 round, as wide as it is given.
@MainActor
final class CanvasBox: CanvasControl {
    private let height: CGFloat
    init(height: CGFloat) {
        self.height = height
        super.init()
    }

    override var intrinsicSize: CGSize { CGSize(width: width ?? 100, height: height) }
    override var acceptsFocus: Bool { false }

    override func paint(_ scene: inout SoltzCanvas.Scene, _ context: PaintContext) {
        scene.shape(frame, radius: 6, fill: context.color(.quaternarySystemFill))
    }
}

/// A menu item that runs a closure.
final class CanvasMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(chosen), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func chosen() { run() }
}
