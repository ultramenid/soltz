// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SwiftUI

/// New group and Rename group (`GroupSheet`) drawn on the canvas, in the same sheet over the same card: the title, the
/// grouped form's one row with the system's own text field over it, the footer, Cancel and the main action as Pills
/// (`PillControl`: Tab reaches them under Full Keyboard Access).
/// Return is the main action and Escape cancels, as the sheet's buttons had them.
struct GroupSheetCanvas: View {
    @ViewState var form: GroupNaming
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let name = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let footer: String? = if let host = form.host {
            "“\(host.name.flatMap { $0.isEmpty ? nil : $0 } ?? host.host)” moves into it."
        } else if form.folder == nil {
            "Drag hosts onto it, or right-click a host and choose Move to Group."
        } else {
            nil
        }
        let card = GroupCard.Shows(title: form.folder == nil ? "New group" : "Rename group", footer: footer,
                                   action: form.folder == nil ? "Create" : "Rename", disabled: name.isEmpty || name == form.folder?.name)
        GroupCard(shows: card, name: $form.name, cancel: { dismiss() }) {
            let form = form
            workspace.change("Couldn’t Save the Group") {
                if let folder = form.folder { try await workspace.rename(folder, to: name) }
                else { try await workspace.newGroup(name, with: form.host) }
            }
            dismiss()
        }
        .frame(width: Theme.sheetWidth, height: GroupCard.height(card))
        .glassSheet()
    }
}

struct GroupCard: NSViewRepresentable {
    struct Shows: Equatable {
        var title: String
        var footer: String?
        var action: String
        var disabled: Bool
    }

    let shows: Shows
    let name: Binding<String>
    let cancel: () -> Void
    let run: () -> Void

    /// As `GroupSheet` was laid out (`new-group.png`, `new-group-light.png`): the title 20 down and 22 in, the form 20 in
    /// from the card's sides and 60 down, the Pills 26 tall, 8 apart, 16 from the right and the bottom, 21 under the
    /// footer (20 under the section without one).
    static let titleTop: CGFloat = 20, titleX: CGFloat = 22, formTop: CGFloat = 60, formInset: CGFloat = 20
    static let pillHeight = Theme.buttonHeight, pillGap: CGFloat = 8, edge: CGFloat = 16
    static let titleFont = NSFont.systemFont(ofSize: 17, weight: .bold)
    static let cancelFont = NSFont.systemFont(ofSize: 11, weight: .medium), actionFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    static func form(_ shows: Shows, field: NSView?) -> CanvasForm {
        CanvasForm([CanvasForm.Section(footer: shows.footer, rows: [CanvasForm.Row("Name", field: field)])])
    }

    /// The card's height: what is in it, as the sheet is sized by it.
    static func height(_ shows: Shows) -> CGFloat {
        let form = form(shows, field: NSView()).height(forWidth: Theme.sheetWidth - 2 * formInset)
        return formTop + form + (shows.footer == nil ? 20 : 21) + pillHeight + edge
    }

    func makeCoordinator() -> Coordinator { Coordinator(name) }

    func makeNSView(context: Context) -> GroupCardView {
        let view = GroupCardView() ?? GroupCardView(renderer: nil)!
        let coordinator = context.coordinator
        let field = NSTextField(string: name.wrappedValue)
        field.placeholderString = "Group name"
        field.font = ControlLook.font
        field.alignment = .right
        (field.isBordered, field.drawsBackground, field.focusRingType) = (false, false, .none)
        field.lineBreakMode = .byTruncatingHead
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = coordinator
        field.cell?.setAccessibilityLabel("Name") // VoiceOver's element is the cell (the field itself is ignored): its row's label
        view.addSubview(field)
        let parts = RegionsElement()
        parts.regions = { [weak coordinator] in coordinator?.regions() ?? [] }
        parts.paint = { [weak coordinator] rect, state, scene, paint in coordinator?.paint(rect, state, &scene, paint) }
        let cancel = PillControl("Cancel", font: Self.cancelFont) { [weak coordinator] in coordinator?.cancel() }
        let action = PillControl(shows.action, font: Self.actionFont, prominent: true) { [weak coordinator] in coordinator?.submit() }
        let root = Root(parts: parts, form: Self.form(shows, field: field), cancel: cancel, action: action)
        view.root = root
        // Tab goes round the field, then (with Full Keyboard Access) Cancel and the main action, as the sheet's did.
        view.keyStops = [.view(field), .control(cancel), .control(action)]
        view.field = field
        view.onDefaultAction = { [weak coordinator] in coordinator?.submit() }
        view.onCancelAction = { [weak coordinator] in coordinator?.cancel() }
        (coordinator.view, coordinator.field, coordinator.root) = (view, field, root)
        return view
    }

    func updateNSView(_ view: GroupCardView, context: Context) {
        let coordinator = context.coordinator
        (coordinator.name, coordinator.cancelling, coordinator.running) = (name, cancel, run)
        if let field = coordinator.field, field.currentEditor() == nil, field.stringValue != name.wrappedValue {
            field.stringValue = name.wrappedValue
        }
        guard shows != coordinator.shows else { return }
        if coordinator.shows?.footer != shows.footer { coordinator.root?.form.sections = Self.form(shows, field: coordinator.field).sections }
        coordinator.shows = shows
        if let root = coordinator.root { (root.action.title, root.action.enabled) = (shows.action, !shows.disabled) }
        view.needsLayout = true
        view.setNeedsFrame()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: GroupCardView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    /// The card: its title (`parts`, over all of it), the form in its place, Cancel and the main action at its bottom right.
    @MainActor final class Root: Element {
        let parts: RegionsElement
        let form: CanvasForm
        let cancel: PillControl, action: PillControl

        init(parts: RegionsElement, form: CanvasForm, cancel: PillControl, action: PillControl) {
            (self.parts, self.form, self.cancel, self.action) = (parts, form, cancel, action)
            super.init(children: [parts, form, cancel, action])
        }

        override func place(in rect: CGRect) {
            super.place(in: rect) // its frame, and the title over all of it
            form.place(in: CGRect(x: rect.minX + GroupCard.formInset, y: rect.minY + GroupCard.formTop,
                                  width: rect.width - 2 * GroupCard.formInset, height: rect.height - GroupCard.formTop))
            let midY = rect.maxY - GroupCard.edge - GroupCard.pillHeight / 2
            let action = CGRect(x: rect.maxX - GroupCard.edge - self.action.size.width, y: midY - GroupCard.pillHeight / 2,
                                width: self.action.size.width, height: GroupCard.pillHeight)
            self.action.place(in: action)
            cancel.place(in: CGRect(x: action.minX - GroupCard.pillGap - cancel.size.width, y: action.minY, width: cancel.size.width,
                                    height: GroupCard.pillHeight))
        }

        /// The title, then the form (the field, the footer), then Cancel and the main action.
        override func accessibilityElements(in view: NSView) -> [Any] {
            parts.accessibilityElements(in: view) + form.accessibilityElements(in: view) + cancel.accessibilityElements(in: view)
                + action.accessibilityElements(in: view)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var name: Binding<String>
        var shows: Shows?
        var cancelling: () -> Void = {}
        var running: () -> Void = {}
        weak var view: GroupCardView?
        weak var field: NSTextField?
        var root: Root?

        init(_ name: Binding<String>) { self.name = name }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField, field === self.field else { return }
            if name.wrappedValue != field.stringValue { name.wrappedValue = field.stringValue }
        }

        /// Return: the main action, unless it is off.
        func submit() {
            guard shows?.disabled == false else { return }
            running()
        }

        /// Return and Escape in the field, should the window not have offered them to the canvas as key equivalents first:
        /// a field editor takes Escape for completion (`complete:`) before the responder chain would bring it here.
        func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): submit()
            case #selector(NSResponder.cancelOperation(_:)): cancel()
            default: return false
            }
            return true
        }

        func cancel() { cancelling() }

        /// The title laid out once for its words: a paint and each hover ask for it.
        private var laidTitle: (text: String, layout: TextLayout)?
        private var title: TextLayout {
            let text = shows?.title ?? ""
            if let laidTitle, laidTitle.text == text { return laidTitle.layout }
            let made = TextLayout(text, font: GroupCard.titleFont)
            laidTitle = (text, made)
            return made
        }

        func regions() -> [RowRegion] {
            guard let shows else { return [] }
            let title = title
            return [RowRegion(id: "title", rect: CGRect(x: GroupCard.titleX, y: GroupCard.titleTop, width: title.size.width, height: title.size.height),
                              accessibilityLabel: shows.title, accessibilityRole: CanvasAccessibilityElement.heading)]
        }

        func paint(_ rect: CGRect, _: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            guard shows != nil else { return }
            // The title in the labels' colour, as the form's labels read on the glass (measured: 229 in dark, 45 in light).
            scene.text(title, at: CGPoint(x: rect.minX + GroupCard.titleX, y: rect.minY + GroupCard.titleTop), cache: paint.cache, scale: paint.scale,
                       appearance: paint.appearance, opacity: 1.025) // its ink against the old card's: 0.976 dark at 1, 0.916 and 0.941 light at 0.94 and 0.965
        }
    }
}

/// The card's canvas: its field takes the keys as the card opens, as the sheet's `@FocusState` gave them.
final class GroupCardView: CanvasView {
    weak var field: NSTextField?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let field, let window = self.window, field.currentEditor() == nil else { return }
            window.makeFirstResponder(field)
        }
    }
}
