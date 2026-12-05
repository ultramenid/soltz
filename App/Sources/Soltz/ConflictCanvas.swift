// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzFilesUI
import SwiftUI

/// A copy's name conflict (`transferConflicts`) as a card on the canvas, as SoltzFilesUI's own sheet asks it: the app's
/// icon, what is in the way and what replacing (or merging, a folder onto a folder) does, Apply to All while more of the
/// same batch waits, and Stop, Replace or Merge, and Skip. Return skips (it never replaces a file), Escape stops.
struct ConflictCanvasView: View {
    let pending: TransferQueue.PendingConflict
    let resolve: (ConflictResolution) -> Void

    var body: some View {
        ConflictCard(shows: ConflictCard.Shows(pending), resolve: resolve)
            .frame(width: ConflictCard.width, height: ConflictCard.height(ConflictCard.Shows(pending)))
            .glassSheet()
            .interactiveDismissDisabled()
    }
}

struct ConflictCard: NSViewRepresentable {
    struct Shows: Equatable {
        var title: String
        var detail: String
        var merge: Bool
        var hasMore: Bool

        init(_ pending: TransferQueue.PendingConflict) {
            let conflict = pending.conflict, source = conflict.source
            merge = source.isDir && conflict.destinationIsDir
            title = "An item named “\(source.name)” already exists in this location."
            detail = merge ? "Merging keeps what is there and replaces files with the same names."
                : "Do you want to replace it with the one you’re copying?"
            hasMore = pending.hasMore
        }
    }

    let shows: Shows
    let resolve: (ConflictResolution) -> Void

    /// The SwiftUI sheet's: 440 wide, 20 round, the icon 48 and 14 from the text, 6 between its lines, 16 between
    /// the parts.
    static let width: CGFloat = 440, inset: CGFloat = 20, icon: CGFloat = 48, iconGap: CGFloat = 14, lineGap: CGFloat = 6, gap: CGFloat = 16
    static let titleFont = NSFont.systemFont(ofSize: 13, weight: .bold), detailFont = NSFont.systemFont(ofSize: 13)
    static var textWidth: CGFloat { width - 2 * inset - icon - iconGap }

    static func height(_ shows: Shows) -> CGFloat {
        let text = TextLayout(shows.title, font: titleFont, width: textWidth, maxLines: 0).size.height + lineGap
            + TextLayout(shows.detail, font: detailFont, width: textWidth, maxLines: 0).size.height
        return inset + max(icon, text) + gap + (shows.hasMore ? 16 + gap : 0) + CardRoot.pillHeight + inset
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> CardView {
        let view = CardView() ?? CardView(renderer: nil)!
        let coordinator = context.coordinator
        coordinator.resolve = resolve
        let root = ConflictRoot(shows, coordinator)
        view.root = root
        view.onDefaultAction = { [weak coordinator] in coordinator?.answer(skip: true) }
        view.onCancelAction = { [weak coordinator] in coordinator?.resolve(.cancel) }
        view.keyStops = ([root.applyToAll] + root.actions).map { .control($0) }
        coordinator.root = root
        return view
    }

    func updateNSView(_ view: CardView, context: Context) {
        context.coordinator.resolve = resolve
        guard let root = context.coordinator.root, root.shows != shows else { return }
        root.shows = shows
        view.needsLayout = true
        view.setNeedsFrame()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CardView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    @MainActor final class Coordinator {
        var resolve: (ConflictResolution) -> Void = { _ in }
        weak var root: ConflictRoot?

        /// Skip, or Replace (Merge); for the rest of the batch too while Apply to All is on.
        func answer(skip: Bool) {
            let all = root?.shows.hasMore == true && root?.applyToAll.isOn == true
            resolve(skip ? (all ? .skipAll : .skip) : (all ? .overwriteAll : .overwrite))
        }
    }
}

/// The card's parts: the icon and the two lines (painted, read by VoiceOver), Apply to All, and the three Pills: Stop
/// at the left, Replace or Merge, and Skip, the main one.
@MainActor
final class ConflictRoot: Element {
    var shows: ConflictCard.Shows { didSet { if shows != oldValue { refresh() } } }
    let header = RegionsElement()
    let applyToAll = CanvasCheckbox("Apply to All", controlSize: .regular) // the old sheet had no `.glassSheet()`: regular controls
    private(set) var actions: [PillControl] = []
    private let stop: PillControl, replace: PillControl, skip: PillControl

    init(_ shows: ConflictCard.Shows, _ coordinator: ConflictCard.Coordinator) {
        self.shows = shows
        stop = PillControl("Stop", font: CardRoot.cancelFont) { [weak coordinator] in coordinator?.resolve(.cancel) }
        replace = PillControl(shows.merge ? "Merge" : "Replace", font: CardRoot.cancelFont) { [weak coordinator] in coordinator?.answer(skip: false) }
        skip = PillControl("Skip", font: CardRoot.actionFont, prominent: true) { [weak coordinator] in coordinator?.answer(skip: true) }
        super.init(children: [])
        actions = [stop, replace, skip]
        header.regions = { [weak self] in self?.textRegions() ?? [] }
        header.paint = { [weak self] rect, _, scene, paint in self?.paintHeader(rect, &scene, paint) }
        refresh()
    }

    private func refresh() {
        replace.title = shows.merge ? "Merge" : "Replace"
        children = [header] + (shows.hasMore ? [applyToAll] : []) + actions
        canvas?.needsLayout = true
        setNeedsFrame()
    }

    private var title: TextLayout { TextLayout(shows.title, font: ConflictCard.titleFont, width: ConflictCard.textWidth, maxLines: 0) }
    private var detail: TextLayout { TextLayout(shows.detail, font: ConflictCard.detailFont, color: .secondaryLabelColor, width: ConflictCard.textWidth, maxLines: 0) }

    private var textX: CGFloat { frame.minX + ConflictCard.inset + ConflictCard.icon + ConflictCard.iconGap }

    private func textRegions() -> [RowRegion] {
        let top = frame.minY + ConflictCard.inset, title = title
        return [RowRegion(id: "title", rect: CGRect(x: textX, y: top, width: ConflictCard.textWidth, height: title.size.height),
                          accessibilityLabel: shows.title, accessibilityRole: CanvasAccessibilityElement.heading),
                RowRegion(id: "detail", rect: CGRect(x: textX, y: top + title.size.height + ConflictCard.lineGap, width: ConflictCard.textWidth,
                                                     height: detail.size.height), accessibilityLabel: shows.detail)]
    }

    private func paintHeader(_ rect: CGRect, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
        let top = rect.minY + ConflictCard.inset
        // The app's own, as an alert has: a file's icon is its type's, which is the logo of whatever app opens that type.
        scene.image("conflict:app", in: CGRect(x: rect.minX + ConflictCard.inset, y: top, width: ConflictCard.icon, height: ConflictCard.icon),
                    cache: paint.cache, scale: paint.scale) { NSApp.applicationIconImage }
        let title = title
        scene.text(title, at: CGPoint(x: textX, y: top), cache: paint.cache, scale: paint.scale, appearance: paint.appearance,
                   opacity: CardRoot.ink(secondary: false, dark: paint.isDark))
        scene.text(detail, at: CGPoint(x: textX, y: top + title.size.height + ConflictCard.lineGap), cache: paint.cache, scale: paint.scale,
                   appearance: paint.appearance, opacity: CardRoot.ink(secondary: true, dark: paint.isDark))
    }

    override func place(in rect: CGRect) {
        super.place(in: rect)
        header.place(in: rect)
        let text = title.size.height + ConflictCard.lineGap + detail.size.height
        var y = rect.minY + ConflictCard.inset + max(ConflictCard.icon, text) + ConflictCard.gap
        if shows.hasMore {
            let size = applyToAll.size
            applyToAll.place(in: CGRect(x: rect.minX + ConflictCard.inset, y: y + (16 - size.height) / 2, width: size.width, height: size.height))
            y += 16 + ConflictCard.gap
        }
        let height = CardRoot.pillHeight
        stop.place(in: CGRect(x: rect.minX + ConflictCard.inset, y: y, width: stop.size.width, height: height))
        var right = rect.maxX - ConflictCard.inset
        for pill in [skip, replace] {
            pill.place(in: CGRect(x: right - pill.size.width, y: y, width: pill.size.width, height: height))
            right -= pill.size.width + CardRoot.pillGap
        }
    }

    /// The icon, the two lines, Apply to All, then Stop, Replace (Merge) and Skip.
    override func accessibilityElements(in view: NSView) -> [Any] {
        header.accessibilityElements(in: view) + (shows.hasMore ? applyToAll.accessibilityElements(in: view) : [])
            + actions.flatMap { $0.accessibilityElements(in: view) }
    }
}
