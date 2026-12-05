// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SwiftUI

/// Find in a terminal's history on the canvas (docs/gpu-interface.md): the glass capsule over the pane's
/// top right corner (SwiftUI's), and in it the magnifier, the system's field, "n of m" and Older, Newer and Close drawn
/// on the canvas. The field finds as it is typed in, Return goes on up and ⇧Return back down, Escape closes; the field
/// takes the keys as the bar opens and at each ⌘F.
struct FindBarCanvas: View {
    let session: TerminalSession
    @Environment(Workspace.self) private var workspace

    var body: some View {
        if let find = session.find {
            let count = FindStrip.count(find)
            FindStrip(session: session, workspace: workspace, text: find.text, count: count, asked: find.asked)
                .frame(width: FindStrip.width(count: count), height: Theme.searchField)
                .transaction { $0.animation = nil } // its width at once as the count changes: no drawable a step
                .glassEffect(.regular, in: .capsule)
                .padding(Theme.barInset)
                // A fade, no scale: a scale gave the canvas a new size on every frame.
                .transition(Theme.paneArrival)
        }
    }
}

struct FindStrip: NSViewRepresentable {
    let session: TerminalSession
    let workspace: Workspace
    let text: String
    let count: String
    let asked: Int

    // MARK: Measures (the SwiftUI bar's, find.png: 278 wide with "1 of 2")

    /// From the capsule's ends (`barInset * 2`), between the parts (`barInset`).
    static let inset = Theme.barInset * 2, spacing = Theme.barInset
    static let symbolFont = NSFont.systemFont(ofSize: 10, weight: .medium) // `Theme.chrome`
    static let countFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular) // `Theme.caption`, monospaced digits
    static let fieldFont = NSFont.systemFont(ofSize: 11) // `Theme.body`
    static let buttons: [(id: String, symbol: String, label: String, tip: String)] = [
        ("older", "chevron.up", "Older Match", "Older (Return)"),
        ("newer", "chevron.down", "Newer Match", "Newer (Shift-Return)"),
        ("close", "xmark", "Close", "Close (Escape)"),
    ]

    static func count(_ find: TerminalSession.Find) -> String {
        find.text.isEmpty ? "" : find.place.total == 0 ? "None" : "\(find.place.current ?? 0) of \(find.place.total)"
    }

    /// A symbol's width as SwiftUI lays an `Image(systemName:)` out at `Theme.chrome` (a borderless button adds none).
    @MainActor static func symbolWidth(_ name: String) -> CGFloat {
        if let have = symbolWidths[name] { return have }
        let width = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: symbolFont.pointSize, weight: .medium))?.size.width ?? symbolFont.pointSize
        symbolWidths[name] = width
        return width
    }
    @MainActor private static var symbolWidths: [String: CGFloat] = [:]

    @MainActor static func countLayout(_ count: String) -> TextLayout {
        if let laid = laidCount, laid.text == count { return laid.layout }
        let made = TextLayout(count, font: countFont, color: .secondaryLabelColor)
        laidCount = (count, made)
        return made
    }
    @MainActor private static var laidCount: (text: String, layout: TextLayout)?

    /// The parts from the capsule's left: the magnifier, the field, the count, the three buttons.
    @MainActor static func layout(count: String, height: CGFloat = Theme.searchField) -> (magnifier: CGRect, field: CGRect, count: CGRect, buttons: [CGRect]) {
        var x = inset
        func next(_ width: CGFloat) -> CGRect {
            defer { x += width + spacing }
            return CGRect(x: x, y: 0, width: width, height: height)
        }
        let magnifier = next(symbolWidth("magnifyingglass")), field = next(Theme.fieldWidth)
        let count = next(count.isEmpty ? 0 : countLayout(count).advance(scale: NSScreen.main?.backingScaleFactor ?? 2)) // an empty Text keeps its place
        return (magnifier, field, count, buttons.map { next(symbolWidth($0.symbol)) })
    }

    @MainActor static func width(count: String) -> CGFloat { (layout(count: count).buttons.last?.maxX ?? 0) + inset }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> FindStripView {
        let view = FindStripView() ?? FindStripView(renderer: nil)!
        let coordinator = context.coordinator
        let field = NSTextField(string: text)
        field.cell = FindFieldCell(textCell: text)
        (field.isEditable, field.isSelectable) = (true, true)
        field.placeholderString = "Find in history"
        field.font = Self.fieldFont
        (field.isBordered, field.drawsBackground, field.focusRingType) = (false, false, .none)
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = coordinator
        field.cell?.setAccessibilityLabel("Find")
        view.addSubview(field)
        let parts = RegionsElement()
        parts.regions = { [weak coordinator] in coordinator?.regions() ?? [] }
        parts.paint = { [weak coordinator] rect, state, scene, paint in coordinator?.paint(rect, state, &scene, paint) }
        let root = Root(parts: parts, field: field) { [weak coordinator] in coordinator?.count ?? "" }
        view.root = root
        view.keyStops = [.view(field)] + Self.buttons.map { .region(CanvasRegionStop(parts, id: $0.id)) }
        view.tabWraps = false
        view.field = field
        view.onCancelAction = { [weak coordinator] in coordinator?.close() }
        (coordinator.view, coordinator.field, coordinator.parts) = (view, field, parts)
        return view
    }

    func updateNSView(_ view: FindStripView, context: Context) {
        let coordinator = context.coordinator
        (coordinator.session, coordinator.workspace) = (session, workspace)
        if let field = coordinator.field, field.currentEditor() == nil, field.stringValue != text { field.stringValue = text }
        if coordinator.count != count {
            coordinator.count = count
            view.needsLayout = true
            view.setNeedsFrame()
        }
        // ⌘F again: the field takes the keys back.
        if let was = coordinator.asked, was != asked { view.takeKeys() }
        coordinator.asked = asked
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: FindStripView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    /// The parts over all of the capsule, and the field placed in its slot.
    @MainActor final class Root: Element {
        let parts: RegionsElement
        weak var field: NSTextField?
        let count: () -> String

        init(parts: RegionsElement, field: NSTextField, count: @escaping () -> String) {
            (self.parts, self.field, self.count) = (parts, field, count)
            super.init(children: [parts])
        }

        override func place(in rect: CGRect) {
            super.place(in: rect)
            parts.place(in: rect)
            guard let field else { return }
            let slot = FindStrip.layout(count: count(), height: rect.height).field
            let height = ceil(field.fittingSize.height)
            // The cell sets its text 2 in from its frame, where SwiftUI's plain field has it at the frame's edge, and a point
            // higher, typed in, than centred (find.png: text and selection a point low).
            field.frame = CGRect(x: rect.minX + slot.minX - 2, y: rect.minY + ((rect.height - height) / 2).rounded() - 1, width: slot.width + 2,
                                 height: height)
        }

        /// The field, then the count and the buttons.
        override func accessibilityElements(in view: NSView) -> [Any] {
            // The field's own element (its cell: the field itself is ignored), so the canvas does not list it again.
            NSAccessibility.unignoredChildren(from: field.map { [$0] } ?? []) + parts.accessibilityElements(in: view)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var session: TerminalSession?
        weak var workspace: Workspace?
        weak var view: FindStripView?
        weak var field: NSTextField?
        weak var parts: RegionsElement?
        var count = ""
        var asked: Int?

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField, field === self.field, let session else { return }
            workspace?.find(field.stringValue, in: session)
        }

        /// Return goes on up through the history, ⇧Return back down; Escape closes (a field editor takes Escape for
        /// completion before the responder chain would bring it to the canvas).
        func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): again(older: !NSEvent.modifierFlags.contains(.shift))
            case #selector(NSResponder.cancelOperation(_:)): close()
            default: return false
            }
            return true
        }

        func again(older: Bool) {
            guard let session else { return }
            workspace?.findAgain(older: older, in: session)
        }

        func close() {
            guard let session else { return }
            workspace?.endFind(session)
        }

        func regions() -> [RowRegion] {
            guard let view else { return [] }
            let laid = FindStrip.layout(count: count, height: view.bounds.height)
            var regions = count.isEmpty ? [] : [RowRegion(id: "count", rect: laid.count, accessibilityLabel: count, accessibilityRole: .staticText)]
            for (button, rect) in zip(FindStrip.buttons, laid.buttons) {
                regions.append(RowRegion(id: button.id, rect: rect, toolTip: button.tip, accessibilityLabel: button.label, press: { [weak self] _ in
                    switch button.id {
                    case "older": self?.again(older: true)
                    case "newer": self?.again(older: false)
                    default: self?.close()
                    }
                }, keyFocus: true))
            }
            return regions
        }

        func paint(_ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            let laid = FindStrip.layout(count: count, height: rect.height)
            let secondary = paint.color(.secondaryLabelColor).opacity(CanvasInk.swiftUI(.secondary, paint))
            scene.symbol("magnifyingglass", center: CGPoint(x: rect.minX + laid.magnifier.midX, y: rect.midY), size: FindStrip.symbolFont.pointSize,
                         weight: .medium, color: secondary, cache: paint.cache, scale: paint.scale, monochrome: true)
            if !count.isEmpty {
                let text = FindStrip.countLayout(count)
                scene.text(text, at: CGPoint(x: rect.minX + laid.count.minX, y: CanvasStrip.top(text, in: rect, font: FindStrip.countFont) + 0.5), // 9 pt sits half a point lower in SwiftUI (find.png)
                           cache: paint.cache, scale: paint.scale, appearance: paint.appearance, opacity: CanvasInk.swiftUI(.secondary, paint))
            }
            // A borderless button's symbol: labelColor at some 0.6 at rest (find.png: 179 on 55; by ink against the old,
            // 0.976 dark at 0.6 and 1.21 light), whole while pressed.
            let rest: Float = paint.isDark ? 0.615 : 0.5
            for (button, box) in zip(FindStrip.buttons, laid.buttons) {
                let pressed = state.pressedRegion == button.id
                let ink = (pressed ? 1 : rest) * CanvasInk.swiftUI(.primarySymbol, paint)
                scene.symbol(button.symbol, center: CGPoint(x: rect.minX + box.midX, y: rect.midY), size: FindStrip.symbolFont.pointSize,
                             weight: .medium, color: paint.color(.labelColor).opacity(ink), cache: paint.cache, scale: paint.scale, monochrome: true)
            }
        }
    }
}

/// The field's cell: not typed in, an AppKit field draws its text a point higher than SwiftUI's did (CardCanvas's
/// `LowCell`, measured on the cards); typed in, the field editor is level with it.
final class FindFieldCell: NSTextFieldCell {
    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        super.drawInterior(withFrame: frame.offsetBy(dx: 0, dy: view.isFlipped ? 1 : -1), in: view)
    }
}

/// The bar's canvas: its field takes the keys as the bar opens and at each ⌘F.
final class FindStripView: CanvasView {
    weak var field: NSTextField?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { takeKeys() }
    }

    func takeKeys() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let field, let window = self.window, field.currentEditor() == nil else { return }
            window.makeFirstResponder(field)
        }
    }
}
