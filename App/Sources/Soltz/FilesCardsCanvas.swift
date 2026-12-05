// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzFilesUI
import SwiftUI

extension FilesCards {
    /// The Files pane's popups as cards on the canvas (`FilePaneView`'s `cards`): Search Subfolders… and Permissions….
    @MainActor static var soltz: FilesCards {
        FilesCards(search: { AnyView(FileSearchCanvasView(card: $0)) }, permissions: { AnyView(PermissionsCanvasView(card: $0)) })
    }
}

// MARK: - Permissions

/// Permissions… as a card (SoltzFilesUI's `FilePermissionsCard`): each of the twelve mode bits a checkbox, mixed where the
/// items disagree, the octal mode typed or following the boxes with `ls -l`'s letters beside it, the user and group on a
/// host, Apply to Everything Inside for a folder, and Cancel and Apply, Apply only once something would change. Return
/// applies, Escape cancels; the octal field has the keys as it opens.
struct PermissionsCanvasView: View {
    let card: FilePermissionsCard
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PermissionsCard(card: card, close: { dismiss() })
            .frame(width: Theme.sheetWidth, height: PermissionsCard.height(card))
            .glassSheet()
    }
}

struct PermissionsCard: NSViewRepresentable {
    let card: FilePermissionsCard
    let close: () -> Void

    @MainActor static func height(_ card: FilePermissionsCard) -> CGFloat {
        CardRoot(form: CanvasForm(Controls(card, delegate: nil).sections)).height(forWidth: Theme.sheetWidth)
    }

    func makeCoordinator() -> Coordinator { Coordinator(card) }

    func makeNSView(context: Context) -> CardView {
        let view = CardView() ?? CardView(renderer: nil)!
        let coordinator = context.coordinator
        let controls = coordinator.controls
        for field in controls.fields { view.addSubview(field) }
        let root = CardRoot(form: CanvasForm(controls.sections))
        root.title = card.title
        let cancel = PillControl("Cancel", font: CardRoot.cancelFont) { [weak coordinator] in coordinator?.close() }
        let apply = PillControl(card.applyTitle, font: CardRoot.actionFont, prominent: true) { [weak coordinator] in coordinator?.apply() }
        root.setActions([cancel, apply])
        view.root = root
        view.firstField = controls.octal
        view.keyStops = controls.boxes.map { .control($0) } + controls.fields.map { .view($0) } + [controls.recursive].compactMap { $0 }.map { .control($0) }
            + [cancel, apply].map { .control($0) }
        view.onDefaultAction = { [weak coordinator] in coordinator?.apply() }
        view.onCancelAction = { [weak coordinator] in coordinator?.close() }
        (coordinator.view, coordinator.applyPill) = (view, apply)
        coordinator.close = close
        coordinator.show()
        return view
    }

    func updateNSView(_: CardView, context: Context) {
        context.coordinator.close = close
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CardView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    @MainActor final class Controls {
        /// The bits' boxes in the card's order: owner, group, others (read, write, execute), then the special three.
        let boxes: [CanvasCheckbox]
        let octal: NSTextField, owner: NSTextField?, group: NSTextField?
        let symbolic = CanvasLabel("", secondary: true)
        let recursive: CanvasToggle?
        let sections: [CanvasForm.Section]

        init(_ card: FilePermissionsCard, delegate: NSTextFieldDelegate?) {
            var boxes: [CanvasCheckbox] = []
            for who in ["Owner", "Group", "Others"] {
                for what in ["Read", "Write", "Execute"] {
                    let box = CanvasCheckbox(what)
                    box.label = "\(who) \(what.lowercased())"
                    boxes.append(box)
                }
            }
            for title in ["Set user ID", "Set group ID", "Sticky"] { // called by their own titles, not their row's
                let box = CanvasCheckbox(title)
                box.label = title
                boxes.append(box)
            }
            self.boxes = boxes
            octal = cardField("Octal", prompt: "Mixed", delegate: delegate)
            octal.font = .monospacedSystemFont(ofSize: ControlLook.font.pointSize, weight: .regular)
            symbolic.monospacedDigits = true
            owner = card.ownership ? cardField("User", prompt: "Unchanged", delegate: delegate) : nil
            group = card.ownership ? cardField("Group", prompt: "Unchanged", delegate: delegate) : nil
            recursive = card.folders ? CanvasToggle() : nil

            func row(_ title: String, _ boxes: ArraySlice<CanvasCheckbox>) -> CanvasForm.Row {
                CanvasForm.Row(title, accessories: Array(boxes), spacing: 12)
            }
            var mode = [CanvasForm.Row("Octal", accessories: [symbolic], field: octal)]
            if let owner, let group { mode += [CanvasForm.Row("User", field: owner), CanvasForm.Row("Group", field: group)] }
            var sections = [CanvasForm.Section(rows: [row("Owner", boxes[0..<3]), row("Group", boxes[3..<6]), row("Others", boxes[6..<9])]),
                            CanvasForm.Section(rows: [row("Special", boxes[9..<12])]),
                            CanvasForm.Section(rows: mode)]
            if let recursive {
                sections.append(CanvasForm.Section(rows: [CanvasForm.Row("Apply the changes to everything inside", accessories: [recursive])]))
            }
            self.sections = sections
        }

        var fields: [NSTextField] { [octal, owner, group].compactMap { $0 } }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        let card: FilePermissionsCard
        lazy var controls = Controls(card, delegate: self)
        var bits: [Bool?]
        var close: () -> Void = {}
        weak var view: CardView?
        weak var applyPill: PillControl?

        init(_ card: FilePermissionsCard) {
            self.card = card
            bits = card.initial
            super.init()
            for (index, box) in controls.boxes.enumerated() {
                box.onChange = { [weak self] on in
                    guard let self else { return }
                    bits[index] = on
                    controls.octal.stringValue = card.octal(bits) ?? "" // the boxes write the mode, as the sheet's did
                    show()
                }
            }
        }

        /// The bits onto the boxes, the letters, and whether Apply would change anything.
        func show() {
            for (box, bit) in zip(controls.boxes, bits) { (box.isOn, box.mixed) = (bit == true, bit == nil) }
            if controls.octal.currentEditor() == nil, controls.octal.stringValue != card.octal(bits) ?? "" {
                controls.octal.stringValue = card.octal(bits) ?? ""
            }
            controls.symbolic.text = card.symbolic(bits)
            applyPill?.enabled = card.changes(bits, owner: controls.owner?.stringValue ?? "", group: controls.group?.stringValue ?? "")
            view?.needsLayout = true // the letters' width
        }

        func controlTextDidChange(_ note: Notification) {
            if (note.object as? NSTextField) === controls.octal, let parsed = card.parse(controls.octal.stringValue, current: bits), parsed != bits {
                bits = parsed
            }
            show()
        }

        /// Return and Escape in a field.
        func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): apply()
            case #selector(NSResponder.cancelOperation(_:)): close()
            default: return false
            }
            return true
        }

        func apply() {
            let owner = controls.owner?.stringValue ?? "", group = controls.group?.stringValue ?? ""
            guard card.changes(bits, owner: owner, group: group) else { return }
            card.apply(bits, owner: owner, group: group, recursive: controls.recursive?.isOn ?? false)
            close()
        }
    }
}

// MARK: - Search

/// Search Subfolders… as a card (SoltzFilesUI's `FileSearchCard`): a field, the items under the folder whose names
/// have what was typed (a pause in the typing first, the nearest folders first, each row its icon, its name and its
/// folder), what the search says at the bottom with a spinner while it walks, and Cancel and Go. The field keeps the
/// keys while ↑ and ↓ move the selection; Return or a double click goes to the item selected, Escape cancels.
struct FileSearchCanvasView: View {
    let card: FileSearchCard
    @Environment(\.dismiss) private var dismiss
    @ViewState private var query: String
    @ViewState private var results = FileSearchResults()
    @ViewState private var searching = false
    @ViewState private var failure: String?

    init(card: FileSearchCard) {
        self.card = card
        _query = ViewState(initialValue: card.query)
    }

    var body: some View {
        SearchSubfoldersCard(card: card, shows: .init(query: query, results: results, searching: searching, failure: failure), query: $query,
                        close: { dismiss() })
            .frame(width: SearchSubfoldersCard.width, height: SearchSubfoldersCard.height)
            .glassSheet()
            // A new text ends the walk of the one before, and closing the card ends the last.
            .task(id: query) { await search() }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        failure = nil
        guard !text.isEmpty else {
            (results, searching) = (FileSearchResults(), false)
            return
        }
        searching = true
        do {
            // A pause in the typing first, so a host is not asked once per letter and prior matches don't flash away.
            try await Task.sleep(for: .milliseconds(300))
            results = FileSearchResults()
            let found = try await card.search(text) { if !Task.isCancelled { results = $0 } }
            if !Task.isCancelled { results = found }
            searching = false
        } catch {
            guard !Task.isCancelled else { return } // a walk the next letter stopped has nothing to say
            (failure, searching) = (error.localizedDescription, false)
        }
    }
}

struct SearchSubfoldersCard: NSViewRepresentable {
    struct Shows: Equatable {
        var query: String
        var results: FileSearchResults
        var searching: Bool
        var failure: String?

        /// What the bottom says: why the walk stopped, that it walks, or how many it found.
        var status: String? {
            if let cutShort = results.cutShort { return cutShort }
            if searching { return "Searching…" }
            let count = results.entries.count
            return count == 0 ? nil : count == 1 ? "1 item" : "\(count) items"
        }

        /// In the list's place while it has nothing to show: why, or that nothing was found.
        var empty: (symbol: String, title: String, detail: String)? {
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if let failure { return ("exclamationmark.triangle", "Couldn’t Search", failure) }
            if results.entries.isEmpty, !searching, !text.isEmpty {
                return ("magnifyingglass", "No Results for “\(text)”", "Check the spelling or try a new search.")
            }
            return nil
        }
    }

    let card: FileSearchCard
    let shows: Shows
    let query: Binding<String>
    let close: () -> Void

    /// The sheet's: 520 by 440, 20 round.
    static let width: CGFloat = 520, height: CGFloat = 440

    func makeCoordinator() -> Coordinator { Coordinator(card) }

    func makeNSView(context: Context) -> CardView {
        let view = CardView() ?? CardView(renderer: nil)!
        let coordinator = context.coordinator
        view.addSubview(coordinator.field)
        let card = CardRoot(form: CanvasForm())
        card.title = self.card.title
        let spinner = NSProgressIndicator()
        (spinner.style, spinner.controlSize, spinner.isDisplayedWhenStopped) = (.spinning, .small, false)
        spinner.setAccessibilityElement(false) // the words beside it say the same
        view.addSubview(spinner)
        card.spinner = spinner
        let cancel = PillControl("Cancel", font: CardRoot.cancelFont) { [weak coordinator] in coordinator?.close() }
        let go = PillControl("Go", font: CardRoot.actionFont, prominent: true) { [weak coordinator] in coordinator?.go() }
        card.setActions([cancel, go])
        let root = SearchRoot(card: card, field: coordinator.field, list: coordinator.list)
        view.root = root
        view.firstField = coordinator.field
        view.keyStops = [.view(coordinator.field), .control(cancel), .control(go)]
        view.onDefaultAction = { [weak coordinator] in coordinator?.go() }
        view.onCancelAction = { [weak coordinator] in coordinator?.close() }
        (coordinator.view, coordinator.root, coordinator.goPill, coordinator.spinner) = (view, root, go, spinner)
        coordinator.field.stringValue = query.wrappedValue
        return view
    }

    func updateNSView(_ view: CardView, context: Context) {
        let coordinator = context.coordinator
        (coordinator.query, coordinator.close) = (query, close)
        guard shows != coordinator.shows else { return }
        coordinator.shows = shows
        coordinator.update(shows)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CardView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    /// The card (its title, the words and spinner at the bottom, the Pills), the field under the title, and the list
    /// between, or what it says in the list's place.
    @MainActor final class SearchRoot: Element {
        let card: CardRoot
        let fieldBox = Element()
        let list: ListElement
        weak var field: NSTextField?
        var empty: (symbol: String, title: String, detail: String)? { didSet { setNeedsFrame() } }

        /// The field 26 tall under the title, 12 between the parts (`spacing: 12`), the list to 12 over the Pills.
        static let fieldTop: CGFloat = 54, fieldHeight = Theme.buttonHeight, gap: CGFloat = 12

        init(card: CardRoot, field: NSTextField, list: ListElement) {
            (self.card, self.field, self.list) = (card, field, list)
            super.init(children: [card, fieldBox, list])
        }

        override func place(in rect: CGRect) {
            super.place(in: rect)
            let inset = CardRoot.formInset
            fieldBox.place(in: CGRect(x: rect.minX + inset, y: rect.minY + Self.fieldTop, width: rect.width - 2 * inset, height: Self.fieldHeight))
            let top = fieldBox.frame.maxY + Self.gap, bottom = rect.maxY - CardRoot.edge - CardRoot.pillHeight - Self.gap
            list.place(in: CGRect(x: rect.minX + inset - 10, y: top, width: rect.width - 2 * (inset - 10), height: max(bottom - top, 0)))
            if let field, let canvas { // its text after the magnifier, 8 from the box's ends
                let box = fieldBox.frame
                let text = CGRect(x: box.minX + 26, y: box.midY - 8, width: box.width - 26 - 8, height: 16)
                field.frame = canvas.convert(text, to: field.superview)
            }
        }

        override func paint(_ scene: inout SoltzCanvas.Scene, _ context: PaintContext) {
            // The field's quiet fill, as the panes' header field (`field(style)`), and its magnifier.
            let box = fieldBox.frame
            scene.shape(box, radius: Theme.rowPill / 2 - 4, fill: context.color(.quaternarySystemFill))
            scene.symbol("magnifyingglass", center: CGPoint(x: box.minX + 15, y: box.midY), size: 10,
                         color: context.color(.secondaryLabelColor).opacity(context.onGlass(symbol: true)), cache: context.cache, scale: context.scale)
            super.paint(&scene, context)
            guard let empty else { return }
            // ContentUnavailableView's: the symbol, the title, then the words, in the middle of the list's place.
            let width = list.frame.width - 40
            let title = TextLayout(empty.title, font: .systemFont(ofSize: 13, weight: .bold), width: width, maxLines: 2)
            let detail = TextLayout(empty.detail, font: .systemFont(ofSize: 11), color: .secondaryLabelColor, width: width, maxLines: 3)
            let symbol: CGFloat = 30, whole = symbol + 10 + title.size.height + 4 + detail.size.height
            var y = (list.frame.midY - whole / 2).rounded()
            scene.symbol(empty.symbol, center: CGPoint(x: list.frame.midX, y: y + symbol / 2), size: 26,
                         color: context.color(.secondaryLabelColor).opacity(context.onGlass(symbol: true)), cache: context.cache, scale: context.scale)
            y += symbol + 10
            scene.text(title, at: CGPoint(x: (list.frame.midX - title.size.width / 2).rounded(), y: y), cache: context.cache, scale: context.scale,
                       appearance: context.appearance, opacity: context.onGlassPrimary)
            y += title.size.height + 4
            scene.text(detail, at: CGPoint(x: (list.frame.midX - detail.size.width / 2).rounded(), y: y), cache: context.cache, scale: context.scale,
                       appearance: context.appearance, opacity: context.onGlass(symbol: false))
        }

        /// The title, the field, the rows (or what is said in their place), then the words at the bottom and the Pills.
        override func accessibilityElements(in view: NSView) -> [Any] {
            let cardOnes = card.accessibilityElements(in: view)
            var mine: [Any] = field.map { NSAccessibility.unignoredChildren(from: [$0]) } ?? []
            if let empty {
                mine.append(CanvasAccessibilityElement(view: view, frame: CanvasAccessibilityElement.inParent(list.frame, of: view), role: .staticText,
                                                       label: "\(empty.title). \(empty.detail)", press: nil))
            } else {
                mine += list.accessibilityElements(in: view)
            }
            return Array(cardOnes.prefix(1)) + mine + cardOnes.dropFirst()
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        let card: FileSearchCard
        var query: Binding<String>?
        var shows: Shows?
        var close: () -> Void = {}
        let field: NSTextField
        let list = ListElement()
        weak var view: CardView?
        var root: SearchRoot?
        weak var goPill: PillControl?
        weak var spinner: NSProgressIndicator?
        private var entries: [FileEntry] = []
        private var texts: [String: TextLayout] = [:]
        static let nameFont = NSFont.systemFont(ofSize: 10, weight: .medium), folderFont = NSFont.systemFont(ofSize: 10)

        init(_ card: FileSearchCard) {
            self.card = card
            field = NSTextField(string: "")
            super.init()
            (field.isBordered, field.drawsBackground, field.focusRingType) = (false, false, .none)
            field.placeholderString = "Name"
            field.font = .systemFont(ofSize: 10)
            field.cell?.isScrollable = true
            field.cell?.wraps = false
            field.delegate = self
            field.cell?.setAccessibilityLabel("Search by name in this folder and its subfolders")
            list.selectable = true
            list.allowsMultipleSelection = false
            list.showsScroller = true
            list.rowHeight = 24
            list.insets = (4, 4)
            list.paintRow = { [weak self] index, rect, state, scene, paint in self?.paint(index, rect, state, &scene, paint) }
            list.onSelectionChange = { [weak self] _ in self?.selected() }
            list.onOpen = { [weak self] rows in if let row = rows.first { self?.pick(row) } }
            list.accessibilityLabel = { [weak self] index in self?.entry(index).map { $0.isDir ? "\($0.name), folder" : $0.name } }
            list.accessibilityValue = { [weak self] index in
                guard let self, let entry = entry(index) else { return nil }
                let folder = card.folder(of: entry)
                return folder.isEmpty ? nil : "in \(folder)"
            }
            list.toolTip = { [weak self] index, _ in
                guard let self, let entry = entry(index) else { return nil }
                let folder = card.folder(of: entry)
                return folder.isEmpty ? entry.name : folder + "/" + entry.name
            }
            list.typeSelectLabel = { [weak self] index in self?.entry(index)?.name }
        }

        func entry(_ index: Int) -> FileEntry? { entries.indices.contains(index) ? entries[index] : nil }

        func update(_ shows: Shows) {
            let selectedID = list.selection.first.flatMap(entry)?.id
            if shows.results.entries != entries {
                entries = shows.results.entries
                texts.removeAll(keepingCapacity: true)
                list.rowCount = entries.count
                // Return goes to what is highlighted: the same item if it is still found, else the first.
                let keep = selectedID.flatMap { id in entries.firstIndex { $0.id == id } } ?? (entries.isEmpty ? nil : 0)
                list.select(keep.map { IndexSet(integer: $0) } ?? IndexSet())
                list.setNeedsFrame()
            }
            root?.empty = shows.empty
            root?.card.note = shows.status
            if shows.searching { spinner?.startAnimation(nil) } else { spinner?.stopAnimation(nil) }
            selected()
        }

        private func selected() {
            goPill?.enabled = !list.selection.isEmpty
        }

        private func laid(_ key: String, _ text: String, _ font: NSFont, _ color: NSColor, width: CGFloat, truncation: Truncation) -> TextLayout {
            if let have = texts[key] { return have }
            let made = TextLayout(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]), width: max(width, 1), maxLines: 1,
                                  truncation: truncation)
            texts[key] = made
            return made
        }

        /// A row as the inset list drew it: the selection 10 in from the sides and 5 round, in the tint while the list has
        /// the keys and grey while the field does; the icon 14 square, the name, the folder at the right.
        func paint(_ index: Int, _ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            guard let entry = entry(index) else { return }
            let cell = rect.insetBy(dx: 16, dy: 0)
            if state.selected {
                let fill = state.focused ? NSColor.selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
                scene.shape(rect.insetBy(dx: 10, dy: 0), radius: 5, fill: paint.color(fill))
            }
            let onTint = state.selected && state.focused
            scene.image("file-icon:" + (entry.isDir ? "dir" : entry.isSymlink ? "link" : (entry.name as NSString).pathExtension.lowercased()),
                        in: CGRect(x: cell.minX, y: rect.minY + ((rect.height - 14) / 2).rounded(), width: 14, height: 14),
                        cache: paint.cache, scale: paint.scale) { entry.icon }
            let folder = card.folder(of: entry)
            let room = cell.width - 14 - 6
            let folderText = laid("\(entry.id)\u{0}f\u{0}\(onTint)", folder, Self.folderFont, onTint ? .white : .secondaryLabelColor,
                                  width: room / 2, truncation: .head)
            let nameText = laid("\(entry.id)\u{0}n\u{0}\(onTint)", entry.name, Self.nameFont, onTint ? .white : .labelColor,
                                width: room - (folder.isEmpty ? 0 : folderText.size.width + 12), truncation: .middle)
            func top(_ text: TextLayout) -> CGFloat { text.top(centeredOn: rect.midY, scale: paint.scale) }
            scene.text(nameText, at: CGPoint(x: cell.minX + 20, y: top(nameText)), cache: paint.cache, scale: paint.scale,
                       appearance: paint.appearance, opacity: onTint ? 1 : paint.onGlassPrimary)
            if !folder.isEmpty {
                scene.text(folderText, at: CGPoint(x: cell.maxX - folderText.size.width, y: top(folderText)), cache: paint.cache, scale: paint.scale,
                           appearance: paint.appearance, opacity: onTint ? 1 : paint.onGlass(symbol: false))
            }
        }

        func controlTextDidChange(_: Notification) {
            query?.wrappedValue = field.stringValue
        }

        /// ↑ and ↓ walk the results while the field keeps the typing; Return goes, Escape cancels.
        func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)): move(1)
            case #selector(NSResponder.moveUp(_:)): move(-1)
            case #selector(NSResponder.insertNewline(_:)): go()
            case #selector(NSResponder.cancelOperation(_:)): close()
            default: return false
            }
            return true
        }

        private func move(_ by: Int) {
            guard !entries.isEmpty else { return }
            let at = list.selection.first.map { $0 + by } ?? 0
            list.select(IndexSet(integer: min(max(at, 0), entries.count - 1)), reveal: true)
            selected()
        }

        func go() {
            if let row = list.selection.first { pick(row) }
        }

        private func pick(_ row: Int) {
            guard let entry = entry(row) else { return }
            card.pick(entry)
            close()
        }
    }
}
