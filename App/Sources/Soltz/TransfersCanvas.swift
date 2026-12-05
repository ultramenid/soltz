// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzFilesUI
import SwiftUI

/// The Transfers card on the canvas (SoltzFilesUI's `TransferQueueView`): a title with Stop All and Clear, and a row a
/// transfer with its name, its route and state, Stop or Retry, its progress and what it skipped. The card's glass and
/// height are SwiftUI's; the rows are drawn when what one shows changes, a 20th of a second apart at most, and a
/// progress tick that changes no pixel draws nothing.
struct TransfersCanvas: View {
    let queue: TransferQueue
    /// The rows' height, as the coordinator last measured it.
    @ViewState private var height: CGFloat = 0

    var body: some View {
        if queue.hasTransfers {
            TransfersList(queue: queue, height: $height)
                .frame(height: max(height, 1))
                .padding(12)
                .glassEffect(.regular, in: .rect(cornerRadius: Theme.paneRadius, style: .continuous))
        }
    }
}

private struct TransfersList: NSViewRepresentable {
    let queue: TransferQueue
    @Binding var height: CGFloat

    func makeCoordinator() -> TransfersCoordinator { TransfersCoordinator() }

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView() ?? CanvasView(renderer: nil)!
        view.identifier = NSUserInterfaceItemIdentifier("transfers")
        view.tabWraps = false
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onHeight = { new in if height != new { height = new } }
        coordinator.watch(queue)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CanvasView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// The title row over the list.
private final class TransfersRoot: Element {
    let head = RegionsElement(), list = ListElement()
    var headHeight: CGFloat = 0

    init() { super.init(children: []); children = [head, list] }

    override func place(in rect: CGRect) {
        super.place(in: rect) // its own frame (the children's are set again just after)
        head.place(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: headHeight))
        let top = headHeight + TransfersCoordinator.headGap
        list.place(in: CGRect(x: rect.minX, y: rect.minY + top, width: rect.width, height: max(rect.height - top, 0)))
    }
}

@MainActor
final class TransfersCoordinator {
    // `TransferQueueView`'s measures.
    static let headGap: CGFloat = 8, rowGap: CGFloat = 10, inRow: CGFloat = 6, slot: CGFloat = 56, spacing: CGFloat = 10,
               spacer: CGFloat = 12, button: CGFloat = 20, bar: CGFloat = 12, maxRows: CGFloat = 190, skippedLine: CGFloat = 13,
               disclosure: CGFloat = 21
    static let titleFont = NSFont.systemFont(ofSize: 11, weight: .semibold), nameFont = CanvasFonts.chromeStrong,
               lineFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular), buttonFont = NSFont.systemFont(ofSize: 11),
               captionFont = NSFont.systemFont(ofSize: 10), skippedFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
    /// Where a disclosure's words begin, after its chevron.
    static let disclosureText: CGFloat = 12
    /// Frames are drawn this far apart at least while progress comes in.
    static let least: CFTimeInterval = 0.05

    enum Action: Equatable { case none, stop, retry }

    /// What a row shows: when none of it changed, nothing is drawn.
    struct Row: Equatable {
        var id: String
        var name: String
        var line: String
        var action: Action
        var running: Bool
        /// Thousandths done; nil while the size is unknown (an indeterminate bar).
        var permille: Int?
        var skipped: [String]
        var open: Bool
    }

    struct Head: Equatable { var stopAll = false, clear = false }

    private weak var queue: TransferQueue?
    private weak var view: CanvasView?
    private let root = TransfersRoot()
    private let strip = CanvasStrip()
    private(set) var rows: [Row] = []
    private var head = Head()
    private var opened: Set<String> = []
    private var watching = false
    private var lastFrame: CFTimeInterval = 0, framePending = false
    /// Each open row's skipped paths, as text to select and copy (the old view's `.textSelection(.enabled)`), laid over it.
    private var fields: [String: NSTextField] = [:]
    var onHeight: (CGFloat) -> Void = { _ in }

    func attach(to view: CanvasView) {
        self.view = view
        strip.canvas = view
        view.root = root
        let list = root.list
        list.heightOfRow = { [weak self] index in self?.height(of: index) ?? 0 }
        list.paintRow = { [weak self] index, rect, state, scene, paint in self?.paint(index, rect, state, &scene, paint) }
        list.regions = { [weak self] index, rect in self?.regions(index, rect) ?? [] }
        list.accessibilityLabel = { [weak self] index in self?.rows[safe: index].map { "\($0.name), \($0.line)" } }
        // A copy whose size is not known yet (an indeterminate bar) is "in progress", as SwiftUI's says.
        list.accessibilityValue = { [weak self] index in
            self?.rows[safe: index].flatMap { row in row.running ? row.permille.map { "\($0 / 10) percent" } ?? "In progress" : nil }
        }
        list.accessibilityRole = { _ in .row }
        list.onScroll = { [weak self] _ in self?.placeFields() }
        list.onVisibleRowsChange = { [weak self] _ in self?.placeFields() }
        root.head.regions = { [weak self] in self?.headRegions() ?? [] }
        root.head.paint = { [weak self] rect, state, scene, paint in self?.paintHead(rect, state, &scene, paint) }
    }

    /// Follows the queue by itself, so a progress tick re-evaluates no SwiftUI.
    func watch(_ queue: TransferQueue) {
        guard self.queue !== queue || !watching else { return }
        self.queue = queue
        watching = true
        observe()
    }

    private func observe() {
        guard let queue else { watching = false; return }
        let transfers = withObservationTracking { queue.transfers } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        take(transfers, queue)
    }

    private func take(_ transfers: [TransferQueue.Transfer], _ queue: TransferQueue) {
        let made = transfers.map { transfer -> Row in
            let running = transfer.status == .running
            let action: Action = queue.canRetry(transfer.id) ? .retry : running || transfer.status == .queued ? .stop : .none
            let permille = running && transfer.total > 0 ? Int((Double(min(transfer.transferred, transfer.total)) / Double(transfer.total) * 1000).rounded()) : nil
            return Row(id: transfer.id, name: transfer.label, line: transfer.line, action: action, running: running, permille: permille,
                       skipped: transfer.skipped, open: opened.contains(transfer.id))
        }
        let newHead = Head(stopAll: transfers.count(where: { $0.status == .running || $0.status == .queued }) > 1,
                           clear: transfers.contains(where: \.settled))
        guard made != rows || newHead != head else { return }
        let heights = made.map(Self.height) != rows.map(Self.height) || made.count != rows.count || newHead != head
        (rows, head) = (made, newHead)
        if heights {
            root.headHeight = headHeight
            root.list.rowCount = rows.count
            root.list.invalidateHeights()
            // Told after this pass: it may come from SwiftUI's own update, where state must not change.
            let height = contentHeight
            DispatchQueue.main.async { [weak self] in self?.onHeight(height) }
            view?.needsLayout = true
        }
        placeFields()
        owe()
    }

    /// The skipped paths of each open row in sight, in a selectable field over the row; none for a closed or gone row.
    private func placeFields() {
        guard let view else { return }
        let list = root.list
        var keep: Set<String> = []
        for (index, row) in rows.enumerated() where row.open {
            let rect = list.rect(ofRow: index)
            guard let skipped = layout(row, rect).skipped?.intersection(list.frame), !skipped.isEmpty else { continue }
            keep.insert(row.id)
            let field = fields[row.id] ?? {
                let made = NSTextField(labelWithString: "")
                made.isSelectable = true
                made.drawsBackground = false
                made.usesSingleLineMode = false
                made.maximumNumberOfLines = 0
                view.addSubview(made)
                fields[row.id] = made
                return made
            }()
            let style = NSMutableParagraphStyle()
            (style.minimumLineHeight, style.maximumLineHeight, style.lineBreakMode) = (Self.skippedLine, Self.skippedLine, .byTruncatingMiddle)
            let text = NSAttributedString(string: row.skipped.joined(separator: "\n"),
                                          attributes: [.font: Self.skippedFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
            if field.attributedStringValue != text { field.attributedStringValue = text }
            // Where the canvas drew them: a label's text sits 2 points in from its frame.
            field.frame = CGRect(x: skipped.minX - 2, y: skipped.minY, width: skipped.width + 4, height: skipped.height)
        }
        for (id, field) in fields where !keep.contains(id) {
            field.removeFromSuperview()
            fields[id] = nil
        }
    }

    /// A frame for what changed: at once if the last was a 20th of a second ago, else once at that mark.
    private func owe() {
        guard let view, !framePending else { return }
        let wait = lastFrame + Self.least - CACurrentMediaTime()
        guard wait > 0 else {
            lastFrame = CACurrentMediaTime()
            view.setNeedsFrame()
            return
        }
        framePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            framePending = false
            lastFrame = CACurrentMediaTime()
            self.view?.setNeedsFrame()
        }
    }

    // MARK: Measures

    private var headHeight: CGFloat { head.stopAll || head.clear ? Self.button : strip.text("Transfers", Self.titleFont, .labelColor).size.height }

    private var contentHeight: CGFloat {
        let all = rows.indices.reduce(CGFloat(0)) { $0 + height(of: $1) }
        return headHeight + Self.headGap + min(all, Self.maxRows)
    }

    /// The row's own height, its gap to the next not counted.
    private static func height(_ row: Row) -> CGFloat {
        // The line is the name's height, or the button's when it has one (an empty slot is none tall).
        var height = row.action == .none ? nameHeight : button
        if row.running { height += inRow + bar }
        if !row.skipped.isEmpty { height += inRow + disclosure + (row.open ? CGFloat(row.skipped.count) * skippedLine : 0) }
        return height
    }

    /// A line with no button: SwiftUI's HStack of the name and the 9-pt line, a point over the name's laid height
    /// (measured: files.png's card, its one "Done" row).
    private static let nameHeight = TextLayout("Ag", font: nameFont).size.height + 1

    private func height(of index: Int) -> CGFloat {
        guard let row = rows[safe: index] else { return 0 }
        return Self.height(row) + (index < rows.count - 1 ? Self.rowGap : 0)
    }

    // MARK: The title row

    private func headButtons(_ rect: CGRect) -> [(id: String, title: String, help: String, rect: CGRect)] {
        var trailing = rect.maxX, made: [(String, String, String, CGRect)] = []
        for (on, id, title, help) in [(head.clear, "clear", "Clear", "Clear finished transfers"),
                                      (head.stopAll, "stopAll", "Stop All", "Stop every running and queued transfer")] where on {
            let place = CanvasControls.pillRect(.title(title), font: Self.buttonFont, height: Self.button, trailing: trailing, midY: rect.midY)
            made.insert((id, title, help, place), at: 0)
            trailing = place.minX - 6
        }
        return made.map { (id: $0.0, title: $0.1, help: $0.2, rect: $0.3) }
    }

    private func headRegions() -> [RowRegion] {
        let rect = root.head.frame
        var regions = [RowRegion(id: "title", rect: CGRect(x: rect.minX, y: rect.minY, width: strip.advance("Transfers", Self.titleFont), height: rect.height),
                                 accessibilityLabel: "Transfers", accessibilityRole: .staticText)]
        for button in headButtons(rect) {
            let id = button.id
            regions.append(RowRegion(id: id, rect: button.rect, toolTip: button.help, accessibilityLabel: button.title, press: { [weak self] _ in
                if id == "clear" { self?.queue?.clearCompleted() } else { self?.queue?.cancelAll() }
            }, keyFocus: true, focusRadius: button.rect.height / 2))
        }
        return regions
    }

    private func paintHead(_ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
        strip.paint {
            let title = strip.text("Transfers", Self.titleFont, .labelColor)
            scene.text(title, at: CGPoint(x: rect.minX, y: CanvasStrip.top(title, in: rect, font: Self.titleFont)), cache: paint.cache, scale: paint.scale,
                       appearance: paint.appearance, opacity: CanvasInk.swiftUI(.primary, paint))
            for button in headButtons(rect) {
                CanvasControls.pill(.title(button.title), font: Self.buttonFont, in: button.rect,
                                    state: ControlState(hovered: state.hoveredRegion == button.id, pressed: state.pressedRegion == button.id), &scene, paint)
            }
        }
    }

    // MARK: A row

    private struct Laid {
        var line: CGRect, name: (CGRect, TextLayout), detail: (CGRect, TextLayout), button: CGRect?, bar: CGRect?, disclosure: CGRect?,
            skipped: CGRect?
    }

    /// `TransferRow`'s HStack: the name, a Spacer of 12 at least, the line, the 56-wide slot, 10 apart; under it the bar
    /// and the skipped paths, 6 apart.
    private func layout(_ row: Row, _ rect: CGRect) -> Laid {
        let lineHeight = row.action == .none ? Self.nameHeight : Self.button
        let line = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: lineHeight)
        let room = rect.width - Self.slot - 3 * Self.spacing - Self.spacer
        let ideals = [strip.advance(row.name, Self.nameFont), strip.advance(row.line, Self.lineFont)]
        let widths = CanvasStrip.share(ideals, room: room) { index, offer in
            let laid = index == 0 ? strip.text(row.name, Self.nameFont, .labelColor, width: offer, truncation: .middle)
                : strip.text(row.line, Self.lineFont, .secondaryLabelColor, width: offer, truncation: .middle)
            return strip.advance(of: laid)
        }
        let name = strip.text(row.name, Self.nameFont, .labelColor, width: widths[0] < ideals[0] ? widths[0] : nil, truncation: .middle)
        let detail = strip.text(row.line, Self.lineFont, .secondaryLabelColor, width: widths[1] < ideals[1] ? widths[1] : nil, truncation: .middle)
        let slotX = rect.maxX - Self.slot
        let detailX = slotX - Self.spacing - min(widths[1], ideals[1])
        var laid = Laid(line: line,
                        name: (CGRect(x: rect.minX, y: CanvasStrip.top(name, in: line, font: Self.nameFont), width: min(widths[0], ideals[0]), height: name.size.height), name),
                        // The 9-pt line is centred unraised: `raise` puts it a pixel over SwiftUI's (files-transfer.png).
                        detail: (CGRect(x: detailX, y: line.midY - detail.size.height / 2, width: min(widths[1], ideals[1]), height: detail.size.height), detail),
                        button: nil, bar: nil, disclosure: nil, skipped: nil)
        if row.action != .none {
            laid.button = CanvasControls.pillRect(.title(row.action == .retry ? "Retry" : "Stop"), font: Self.buttonFont, height: Self.button,
                                                  trailing: rect.maxX, midY: line.midY)
        }
        var y = line.maxY
        if row.running {
            laid.bar = CGRect(x: rect.minX, y: y + Self.inRow, width: rect.width, height: Self.bar)
            y += Self.inRow + Self.bar
        }
        if !row.skipped.isEmpty {
            laid.disclosure = CGRect(x: rect.minX, y: y + Self.inRow, width: rect.width, height: Self.disclosure)
            y += Self.inRow + Self.disclosure
            if row.open { laid.skipped = CGRect(x: rect.minX, y: y, width: rect.width, height: CGFloat(row.skipped.count) * Self.skippedLine) }
        }
        return laid
    }

    private func skippedTitle(_ row: Row) -> String { "\(row.skipped.count) \(row.skipped.count == 1 ? "item" : "items") skipped" }

    private func regions(_ index: Int, _ rect: CGRect) -> [RowRegion] {
        guard let row = rows[safe: index] else { return [] }
        let laid = layout(row, rect), id = row.id
        var regions = [RowRegion(id: "line", rect: laid.detail.0, toolTip: row.line)]
        if let button = laid.button {
            let retry = row.action == .retry
            regions.append(RowRegion(id: "action", rect: button, toolTip: retry ? "Retry, keeping what already arrived" : "Stop this transfer",
                                     accessibilityLabel: retry ? "Retry" : "Stop", press: { [weak self] _ in
                if retry { self?.queue?.retry(id) } else { self?.queue?.cancel(id) }
            }, keyFocus: true, focusRadius: button.height / 2))
        }
        if let disclosure = laid.disclosure {
            let width = Self.disclosureText + strip.advance(skippedTitle(row), Self.captionFont)
            regions.append(RowRegion(id: "skipped", rect: CGRect(x: disclosure.minX, y: disclosure.minY, width: width, height: disclosure.height),
                                     accessibilityLabel: skippedTitle(row), accessibilityRole: .disclosureTriangle, press: { [weak self] _ in
                self?.toggle(id)
            }, keyFocus: true))
        }
        return regions
    }

    private func toggle(_ id: String) {
        if opened.contains(id) { opened.remove(id) } else { opened.insert(id) }
        if let queue { take(queue.transfers, queue) }
    }

    private func paint(_ index: Int, _ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
        guard let row = rows[safe: index] else { return }
        let laid = layout(row, rect)
        let fade = Float(strip.glide("in." + row.id, to: 1, from: 0))
        strip.paint {
            scene.text(laid.name.1, at: laid.name.0.origin, cache: paint.cache, scale: paint.scale, appearance: paint.appearance,
                       opacity: fade * CanvasInk.swiftUI(.primary, paint))
            scene.text(laid.detail.1, at: laid.detail.0.origin, cache: paint.cache, scale: paint.scale, appearance: paint.appearance,
                       opacity: fade * CanvasInk.swiftUI(.secondary, paint))
            if let button = laid.button {
                CanvasControls.pill(.title(row.action == .retry ? "Retry" : "Stop"), font: Self.buttonFont, in: button,
                                    state: ControlState(hovered: state.hoveredRegion == "action", pressed: state.pressedRegion == "action"), &scene, paint)
            }
            // SwiftUI's mini linear ProgressView tinted primary, as it reads on the card's glass: the toolkit's bar, moving only while indeterminate.
            if let bar = laid.bar { ProgressBar.paint(in: bar, fraction: row.permille.map { Double($0) / 1000 }, &scene, paint, onGlass: true) }
            if let disclosure = laid.disclosure {
                // The DisclosureGroup's indicator, measured: 10 by 17 px, centred 3.75 in, in the label's colour.
                scene.symbol(row.open ? "chevron.down" : "chevron.right", center: CGPoint(x: disclosure.minX + 3.75, y: disclosure.midY), size: 9, weight: .bold,
                             color: paint.color(.labelColor).opacity(fade * CanvasInk.swiftUI(.primarySymbol, paint)), cache: paint.cache,
                             scale: paint.scale, monochrome: true)
                let words = strip.text(skippedTitle(row), Self.captionFont, .labelColor)
                scene.text(words, at: CGPoint(x: disclosure.minX + Self.disclosureText, y: CanvasStrip.top(words, in: disclosure, font: Self.captionFont)), cache: paint.cache,
                           scale: paint.scale, appearance: paint.appearance, opacity: fade * CanvasInk.swiftUI(.primary, paint))
            }
            if let skipped = laid.skipped, fields[row.id] == nil { // drawn by its field once it has one
                for (line, path) in row.skipped.enumerated() {
                    let text = strip.text(path, Self.skippedFont, .labelColor, width: skipped.width, truncation: .middle)
                    let slot = CGRect(x: skipped.minX, y: skipped.minY + CGFloat(line) * Self.skippedLine, width: skipped.width, height: Self.skippedLine)
                    scene.text(text, at: CGPoint(x: slot.minX, y: CanvasStrip.top(text, in: slot, font: Self.skippedFont)), cache: paint.cache,
                               scale: paint.scale, appearance: paint.appearance, opacity: fade * CanvasInk.swiftUI(.primary, paint))
                }
            }
        }
    }

}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
