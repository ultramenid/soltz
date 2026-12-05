// SPDX-License-Identifier: AGPL-3.0-only
import AppKit

/// How a row is to be painted.
public struct RowState: Equatable, Sendable {
    /// The pointer is over it.
    public var hovered = false
    /// It is in the selection.
    public var selected = false
    /// The list has the keys in the key window: a selection is in the tint, else grey, as a table's.
    public var focused = false
    /// Its context menu is open: AppKit outlines the clicked row meanwhile.
    public var menuTarget = false
    /// The region of it (`RowRegion.id`) the pointer is over: the row is hovered too.
    public var hoveredRegion: String?
    /// The region of it being pressed, while the pointer is still in it: a button's pressed look.
    public var pressedRegion: String?
    /// The region of it with the keyboard's focus (Full Keyboard Access, `RowRegion.keyFocus`): drawn even if it is
    /// drawn only on hover; the toolkit draws its ring.
    public var focusedRegion: String?
}

/// A list of rows, of one height or each of its own (`heightOfRow`), of which only those in view are painted: a frame
/// /// costs the rows on screen, whatever the list's length. Its rows are painted by `paintRow`, as a table's cells draw. It
/// scrolls as a scroll view does (`ScrollMotion`); a wheel by rows (`rowHeight`). `selectable`, it keeps a selection as an
/// AppKit table does: a click selects, ⌘ adds or takes away, ⇧ extends; the arrows move it, ⇧ with them extends it,
/// ⌘A selects all, typing a name's first letters goes to it. Its rows drag out as `dragItems` says.
@MainActor
public final class ListElement: Element {
    public var rowCount = 0 {
        didSet {
            guard rowCount != oldValue else { return }
            selection = IndexSet(selection.filter { $0 < rowCount })
            sideways = [:] // rows made anew: none is scrolled sideways
            if heightOfRow != nil { invalidateHeights() } else { settle() }
            rowsMoved()
            setNeedsFrame()
        }
    }
    /// Every row's height while `heightOfRow` is nil; with it, how far a wheel's line scrolls.
    public var rowHeight: CGFloat = 22 { didSet { setNeedsFrame() } }
    /// Each row's height, when they differ: asked for every row once after the heights were invalidated (setting it,
    /// `rowCount` or `invalidateHeights`), when the list is next measured, painted or asked where a row is; never per
    /// frame. Nil, every row is `rowHeight` tall.
    public var heightOfRow: ((Int) -> CGFloat)? {
        didSet {
            hold(fixedBefore: oldValue == nil)
            sums = nil
            if heightOfRow == nil {
                anchored = nil
                settle()
            }
            rowsMoved()
            setNeedsFrame()
        }
    }
    /// Each row's top below the first's, the last the rows' whole height: built from `heightOfRow` once after an
    /// invalidation, read by every question of where a row is (a binary search), so a scroll costs no more for a long list.
    private var sums: [CGFloat]?
    /// The row at the top of the view when the heights were invalidated, and how far into it the view's top was: put
    /// back there once they are measured again, so rows growing above do not move what is read.
    private var anchored: (row: Int, into: CGFloat)?
    /// The range of rows in view changed (a scroll, a new size, rows changed), told after the list is laid out, never
    /// while it paints: for loading what comes into view.
    public var onVisibleRowsChange: ((Range<Int>) -> Void)?
    /// The offset changed: what is laid over a row follows it, or goes.
    public var onScroll: ((CGFloat) -> Void)?
    private var toldRows: Range<Int>?, toldOffset: CGFloat?
    /// Room above the first row and below the last.
    public var insets = (top: CGFloat(0), bottom: CGFloat(0)) { didSet { setNeedsFrame() } }
    /// Paints row `index` in `rect`, as `state` says it is.
    public var paintRow: (_ index: Int, _ rect: CGRect, _ state: RowState, _ scene: inout Scene, _ context: PaintContext) -> Void = { _, _, _, _, _ in }
    /// A row was clicked: the mouse went down and came up in it. The event says how many times, with what keys.
    public var onClick: (_ index: Int, _ event: NSEvent) -> Void = { _, _ in }
    /// The menu for these rows, or for the list's empty part when there are none: a right click's, or a control click's.
    public var menuForRows: (_ rows: IndexSet) -> NSMenu? = { _ in nil }
    /// What VoiceOver says for a row; nil leaves it unread.
    public var accessibilityLabel: (_ index: Int) -> String? = { _ in nil }
    /// The row under the pointer changed: nil when none is.
    public var onHover: (_ index: Int?) -> Void = { _ in }
    /// The tooltip where the pointer is, in a row: the canvas's, asked again as the pointer moves or the rows under it do.
    public var toolTip: ((_ index: Int, _ point: CGPoint) -> String?)?
    /// The regions of row `index`, which is at `rect`: asked for the row under the pointer, the row clicked and the rows
    /// VoiceOver reads, never for every row.
    public var regions: ((_ index: Int, _ rect: CGRect) -> [RowRegion])?
    /// A row's role for VoiceOver; nil, a row of a list that selects (`.row`), else a button.
    public var accessibilityRole: ((_ index: Int) -> NSAccessibility.Role)?
    /// Whether VoiceOver says a row is selected, for a list whose selection the host draws; nil, by `selection`.
    public var accessibilitySelected: ((_ index: Int) -> Bool)?
    /// What VoiceOver says a row's state is (Expanded, Connected).
    public var accessibilityValue: ((_ index: Int) -> String?)?
    /// VoiceOver pressed a row: told in place of `onClick` with a click made up for it, which a host cannot tell from
    /// the user's (its count, its keys). Nil, the made-up click as before.
    public var onAccessibilityPress: ((_ index: Int) -> Void)?
    /// A row's named actions in VoiceOver's actions menu (Rename, Close).
    public var accessibilityActions: ((_ index: Int) -> [(name: String, run: @MainActor () -> Void)])?
    /// Something dragged over the list, over `row` (nil between or past the rows, and always as it leaves): the
    /// operation it would be, and on `.performed`, none if it was not taken.
    public var onDrop: ((_ phase: DropPhase, _ info: any NSDraggingInfo, _ row: Int?, _ point: CGPoint) -> NSDragOperation)?

    // MARK: Selection

    /// Whether a click selects, and the list takes the keys.
    public var selectable = false
    public var allowsMultipleSelection = true
    public private(set) var selection = IndexSet()
    /// The selection changed by the user's hand (not by `select`).
    public var onSelectionChange: (_ rows: IndexSet) -> Void = { _ in }
    /// A row was double-clicked: these are opened.
    public var onOpen: (_ rows: IndexSet) -> Void = { _ in }
    /// A key, the host's first: true when it took it.
    public var onKey: (_ event: NSEvent) -> Bool = { _ in false }
    /// A row's name, for typing its first letters to go to it.
    public var typeSelectLabel: (_ index: Int) -> String? = { _ in nil }
    /// What dragging these rows carries out; none, they are not dragged.
    public var dragItems: ((_ rows: IndexSet) -> [any NSPasteboardWriting])?
    /// The picture a drag of these rows shows (a chip), centred under the pointer where the drag began; nil, the
    /// system's. Asked once the drag begins.
    public var dragImage: ((_ rows: IndexSet) -> NSImage?)?
    private var anchor: Int?
    private var typed = "", typedAt: TimeInterval = 0
    private var menuRows = IndexSet()

    /// How far down the content is scrolled, in points: below 0 or past `maxOffset` while it is pulled past an end.
    public private(set) var offset: CGFloat {
        get {
            measured() // heights invalidated put the anchored row back first
            return scrolled
        }
        set { scrolled = newValue }
    }
    private var scrolled: CGFloat {
        get { motion.offset }
        set { motion.offset = newValue }
    }
    private let motion = ScrollMotion(axis: .vertical)
    /// Where the spring back last left the content (`scrolled(by:)`).
    private var steppedFrom: CGFloat = 0
    private var springing: Bool { motion.springing }
    /// Whether it is pulled past its ends while its rows fit the view: off, as SwiftUI's `.basedOnSize`, a scroll
    /// there is not taken.
    public var bouncesWhenContentFits: Bool {
        get { motion.bouncesWhenContentFits }
        set { motion.bouncesWhenContentFits = newValue }
    }
    public private(set) var hovered: Int?
    private var regionTracking = RegionTracking()
    private var pointer: CGPoint?
    private var pressed: (row: Int, at: CGPoint, collapse: Bool)?

    // MARK: Scroller

    /// A scroll bar at the right, shown while it scrolls (or always, where the system shows them always).
    public var showsScroller = false
    private var scrollerShownAt: TimeInterval = -10
    private var scrollerDrag: (start: CGFloat, offset: CGFloat)?
    private static let scrollerWidth: CGFloat = 7, scrollerMargin: CGFloat = 2

    public override init(children: [Element] = []) {
        super.init(children: children)
        motion.onStep = { [weak self] in
            guard let self else { return }
            scrolled(by: motion.offset - steppedFrom)
            steppedFrom = motion.offset
            tell()
        }
    }

    public override var takesKeys: Bool { selectable }

    /// The regions Tab stops at: of the rows selected, in a list that selects (Tab goes from the list to them, as from a
    /// table to the buttons of its row), else of the rows in view.
    public override func focusRegions() -> [(key: Int, region: RowRegion)] {
        guard let regions else { return [] }
        let rows = selectable ? selection.filter(visibleRows.contains) : Array(visibleRows)
        return rows.flatMap { index in regions(index, contentRect(ofRow: index)).filter(\.keyFocus).map { (index, $0) } }
    }

    public var contentHeight: CGFloat { insets.top + (measured()?.last ?? CGFloat(rowCount) * rowHeight) + insets.bottom }
    public var maxOffset: CGFloat { max(0, contentHeight - frame.height) }

    /// The rows in view now.
    public var visibleRows: Range<Int> { rows(beyond: 0) }

    /// The rows in view and `extra` points above and below it.
    private func rows(beyond extra: CGFloat) -> Range<Int> {
        let height = frame.height + 2 * extra
        if let sums = measured() {
            guard rowCount > 0, frame.height > 0 else { return 0..<0 }
            let top = offset - insets.top - extra
            let first = max(Self.index(in: sums, above: top) - 1, 0) // the last row whose top is at or above the view's
            let end = Self.index(in: sums, atOrAbove: top + height) // the first whose top is at the bottom edge or below
            return min(first, rowCount)..<min(max(end, first), rowCount)
        }
        guard rowCount > 0, rowHeight > 0, frame.height > 0 else { return 0..<0 }
        let first = Int(((offset - extra - insets.top) / rowHeight).rounded(.down))
        // The row whose top is at the bottom edge is not in view: the last is the one the edge falls in.
        let end = Int(((offset - extra + height - insets.top) / rowHeight).rounded(.up))
        return max(first, 0)..<min(max(end, 0), rowCount)
    }

    /// How far above and below its view it paints its rows, for its canvas to move the picture as it scrolls
    /// (`CanvasView.overscan`), not draw one each step: the canvas is to hold this list alone, as what else it holds
    /// would move with it. Hover is found again once a scroll stops (as AppKit's tracking areas are, after a scroll),
    /// not row by row under the fingers. Its scroller is a view of its own over the canvas then (`KnobView`). Filmed
    /// against drawing each step (SoltzCanvasDemo `--film`): the same pixels at every step of a scroll, a fling and a
    /// spring back, no seam where a new picture replaces a moved one. 0, off.
    public var overscan: CGFloat = 0 {
        didSet {
            if !Self.overscans { overscan = 0 }
            canvas?.overscan = overscan
            setNeedsFrame()
        }
    }
    /// `SOLTZ_OVERSCAN=0` at launch: no list overscans, whatever it asks, to measure one against the other in one build.
    static let overscans = ProcessInfo.processInfo.environment["SOLTZ_OVERSCAN"] != "0"
    /// A scroll is under way: hover waits for its end (`overscan`).
    private var scrollEnds: DispatchWorkItem?

    /// The content moved `by` points down the list (a scroll, a spring back): the picture moved, or a frame asked for.
    private func scrolled(by delta: CGFloat) {
        placeKnob()
        guard overscan > 0, let canvas, canvas.overscan == overscan, canvas.movePicture(by: -delta) else {
            rehover()
            setNeedsFrame()
            return
        }
        scrollEnds?.cancel()
        let ends = DispatchWorkItem { [weak self] in
            self?.rehover()
            self?.setNeedsFrame() // the picture as it is, at the offset to the fraction of a pixel
        }
        scrollEnds = ends
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: ends)
    }

    /// Row `index`'s rectangle where it is now.
    public func rect(ofRow index: Int) -> CGRect {
        if let sums = measured() {
            let index = min(max(index, 0), rowCount)
            return CGRect(x: frame.minX, y: frame.minY + insets.top + sums[index] - offset, width: frame.width,
                          height: index < rowCount ? sums[index + 1] - sums[index] : 0)
        }
        return CGRect(x: frame.minX, y: frame.minY + insets.top + CGFloat(index) * rowHeight - offset, width: frame.width, height: rowHeight)
    }

    public func row(at point: CGPoint) -> Int? {
        if let sums = measured() {
            let y = point.y - frame.minY + offset - insets.top
            guard frame.contains(point), y >= 0 else { return nil }
            let index = Self.index(in: sums, above: y) - 1
            return index < rowCount && y < sums[index + 1] ? index : nil
        }
        guard frame.contains(point), rowHeight > 0 else { return nil }
        let index = Int(((point.y - frame.minY + offset - insets.top) / rowHeight).rounded(.down))
        return (0..<rowCount).contains(index) ? index : nil
    }

    /// Scrolls so `index` is in view, as little as that takes.
    public func reveal(_ index: Int) {
        let row = rect(ofRow: index)
        if row.minY < frame.minY { scroll(to: offset - (frame.minY - row.minY)) } else if row.maxY > frame.maxY { scroll(to: offset + row.maxY - frame.maxY) }
    }

    /// Scrolls so `index`'s middle is in the middle of the view, as near as its ends let it.
    public func scroll(toCenter index: Int) {
        // Not placed yet (no height, or no width its rows are measured for): centred once it is. Centred on a frame of
        // no height, the row went to the top and stayed there (the Find view's picked line under its top edge).
        guard frame.height > 0, frame.width > 0 else { return centering = index }
        centering = nil
        scroll(to: offset + rect(ofRow: index).midY - frame.midY)
    }
    /// A row to centre once the list is placed (`scroll(toCenter:)` before it was).
    private var centering: Int?

    public func scroll(to offset: CGFloat) {
        self.offset = min(max(offset, 0), maxOffset)
        rehover()
        setNeedsFrame()
        tell()
    }

    // MARK: Heights

    /// The rows' heights changed (a new width, new text, a fold, a reload): measured again when next asked. `anchor`,
    /// the row at the top of the view stays where it is on screen, so what is read does not move for rows above it.
    public func invalidateHeights(keeping anchor: Bool = true) {
        guard heightOfRow != nil else {
            settle()
            setNeedsFrame()
            return
        }
        if anchor { hold(fixedBefore: false) } else { anchored = nil }
        sums = nil
        rowsMoved()
        setNeedsFrame()
    }

    /// The row at the top of the view now, kept for when the heights are measured again: by the heights it was laid
    /// out with, which are still the sums, or `rowHeight` each when there were none.
    private func hold(fixedBefore: Bool) {
        guard anchored == nil else { return } // invalidated twice before a measure: the first's is the row on screen
        let y = scrolled - insets.top
        guard y > 0 else { return } // at the top: it stays there
        if let sums, sums.count > 1 {
            let row = min(Self.index(in: sums, above: y) - 1, sums.count - 2)
            anchored = (row, y - sums[row])
        } else if fixedBefore, rowHeight > 0, rowCount > 0 {
            let row = min(Int((y / rowHeight).rounded(.down)), rowCount - 1)
            anchored = (row, y - CGFloat(row) * rowHeight)
        }
    }

    /// The sums of the heights, measured if they were invalidated; nil while every row is `rowHeight` tall.
    @discardableResult
    private func measured() -> [CGFloat]? {
        guard let heightOfRow else { return nil }
        if let sums { return sums }
        var made = [CGFloat](repeating: 0, count: rowCount + 1)
        for index in 0..<rowCount { made[index + 1] = made[index] + max(heightOfRow(index), 0) }
        sums = made
        if let anchored {
            self.anchored = nil
            scrolled = insets.top + made[min(anchored.row, rowCount)] + anchored.into
        }
        settle()
        return made
    }

    /// The first index of `sums` whose value is above `y`: `sums.count` when none is.
    private static func index(in sums: [CGFloat], above y: CGFloat) -> Int {
        var (low, high) = (0, sums.count)
        while low < high {
            let middle = (low + high) / 2
            if sums[middle] > y { high = middle } else { low = middle + 1 }
        }
        return low
    }

    /// The first index of `sums` whose value is `y` or above it: `sums.count` when none is.
    private static func index(in sums: [CGFloat], atOrAbove y: CGFloat) -> Int {
        var (low, high) = (0, sums.count)
        while low < high {
            let middle = (low + high) / 2
            if sums[middle] >= y { high = middle } else { low = middle + 1 }
        }
        return low
    }

    /// The rows moved without a scroll: the canvas lays the list out again, which tells the host what is in view now.
    private func rowsMoved() {
        if onVisibleRowsChange != nil || onScroll != nil || pointer != nil { canvas?.needsLayout = true }
    }

    /// Tells the host of a new offset and new rows in view, each once.
    private func tell() {
        if let onScroll, toldOffset != offset {
            toldOffset = offset
            onScroll(offset)
        }
        if let onVisibleRowsChange {
            let rows = visibleRows
            guard rows != toldRows else { return }
            toldRows = rows
            onVisibleRowsChange(rows)
        }
    }

    /// Selects `rows`, as the host says: no `onSelectionChange` for it.
    public func select(_ rows: IndexSet, reveal: Bool = false) {
        let rows = IndexSet(rows.filter { $0 < rowCount })
        guard rows != selection else { return }
        selection = rows
        anchor = rows.first
        if reveal, let first = rows.first { self.reveal(first) }
        setNeedsFrame()
    }

    /// The user's own choice of rows: none in a list that does not select, whatever the hand did (a click, a drag, a key).
    private func choose(_ rows: IndexSet, anchor: Int?) {
        guard selectable else { return }
        self.anchor = anchor
        guard rows != selection else { return }
        selection = rows
        onSelectionChange(rows)
        setNeedsFrame()
    }

    public override func place(in rect: CGRect) {
        let width = frame.width
        super.place(in: rect)
        if heightOfRow != nil, rect.width != width { invalidateHeights() } // rows that wrap are as tall as the width makes them
        if let centering, centering < rowCount { scroll(toCenter: centering) }
        settle()
        if pointer != nil { rehover() } // rows moved under a pointer standing still
        tell()
    }

    /// Back within the ends, without a spring: the list changed under it.
    private func settle() {
        guard !springing else { return }
        scrolled = min(max(offset, 0), maxOffset)
    }

    public override func paint(_ scene: inout Scene, _ context: PaintContext) {
        if let canvas, canvas.overscan != overscan, overscan > 0 { canvas.overscan = overscan } // a canvas it came to since
        let reach = overscan > 0 && canvas?.overscan == overscan ? overscan : 0
        scene.pushClip(frame.insetBy(dx: 0, dy: -reach))
        for index in rows(beyond: reach) {
            let state = RowState(hovered: index == hovered, selected: selection.contains(index), focused: context.focused,
                                 menuTarget: menuRows.contains(index), hoveredRegion: regionTracking.hovered(index),
                                 pressedRegion: regionTracking.pressed(index), focusedRegion: focusedRegion(key: index))
            let row = rect(ofRow: index), content = contentRect(ofRow: index)
            if content == row {
                paintRow(index, row, state, &scene, context)
            } else { // wider than the list, scrolled sideways by itself: cut to its box
                scene.pushClip(row)
                paintRow(index, content, state, &scene, context)
                scene.popClip()
            }
        }
        paintScroller(&scene, context)
        scene.popClip()
        super.paint(&scene, context)
    }

    // MARK: The scroller

    private var scrollerVisible: Bool {
        guard showsScroller, maxOffset > 0 else { return false }
        return NSScroller.preferredScrollerStyle == .legacy || scrollerDrag != nil || CACurrentMediaTime() - scrollerShownAt < 1
    }

    /// The knob: as long as the view is of the content, where the view is in it.
    private var knob: CGRect {
        let track = frame.insetBy(dx: 0, dy: Self.scrollerMargin)
        let length = max(track.height * frame.height / max(contentHeight, 1), 24)
        let place = maxOffset > 0 ? min(max(offset / maxOffset, 0), 1) : 0
        return CGRect(x: frame.maxX - Self.scrollerWidth - Self.scrollerMargin, y: track.minY + (track.height - length) * place,
                      width: Self.scrollerWidth, height: length)
    }

    private func paintScroller(_ scene: inout Scene, _ context: PaintContext) {
        if knobView != nil || movesPicture { return placeKnob() }
        guard scrollerVisible else { return }
        let ink = context.isDark ? CanvasColor(r: 1, g: 1, b: 1, a: 0.45) : CanvasColor(r: 0, g: 0, b: 0, a: 0.4)
        scene.shape(knob, radius: Self.scrollerWidth / 2, fill: ink)
    }

    /// The scroller shows for a second after a scroll, then is gone by the next frame drawn after it.
    private func showScroller() {
        guard showsScroller else { return }
        scrollerShownAt = CACurrentMediaTime()
        let shownAt = scrollerShownAt
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) { [weak self] in
            guard let self, scrollerShownAt == shownAt else { return }
            if knobView != nil { placeKnob() } else { setNeedsFrame() }
        }
    }

    /// Whether its canvas moves its picture as it scrolls (`overscan`).
    private var movesPicture: Bool { overscan > 0 && canvas?.overscan == overscan }
    /// The knob, while the picture moves as it scrolls: a view of its own over the canvas, as a scroll view's scroller
    /// is, placed as the content moves (a knob drawn in the picture would move with it).
    private var knobView: NSView?

    private func placeKnob() {
        guard movesPicture, let canvas else {
            knobView?.removeFromSuperview()
            knobView = nil
            return
        }
        guard scrollerVisible || knobView != nil else { return }
        let view = knobView ?? KnobView()
        if knobView == nil {
            canvas.addSubview(view) // over the canvas's surface, which is at the bottom
            knobView = view
        }
        let dark = canvas.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        view.layer?.backgroundColor = dark ? CGColor(gray: 1, alpha: 0.45) : CGColor(gray: 0, alpha: 0.4)
        view.layer?.cornerRadius = Self.scrollerWidth / 2
        view.frame = knob
        view.isHidden = !scrollerVisible
    }

    // MARK: Scrolling

    public override func scroll(at point: CGPoint, event: NSEvent) -> Bool {
        guard frame.contains(point) else { return false }
        if contentWidthOfRow != nil, event.hasPreciseScrollingDeltas, let taken = scrollSideways(at: point, event: event) { return taken }
        measured()
        let before = scrolled
        guard motion.scroll(event, maxOffset: maxOffset, length: frame.height, line: rowHeight, canvas: canvas) else { return false }
        if scrolled != before { showScroller() }
        steppedFrom = scrolled
        scrolled(by: scrolled - before)
        tell()
        return true
    }

    // MARK: Rows that scroll sideways by themselves

    /// How wide a row's content is, when it is wider than the list (a wide code block, a table): such a row scrolls
    /// sideways by itself under a trackpad's sideways gesture over it, with its momentum and a rubber band, as a
    /// horizontal scroll view in a vertical one does; a gesture that begins mostly down scrolls the list, whatever it
    /// passes over. `paintRow` and `regions` are given its content's rectangle, moved by its offset and cut to its box.
    /// Nil (or no wider than the list), the row is the list's width.
    public var contentWidthOfRow: ((Int) -> CGFloat?)?
    /// Each row scrolled sideways, by row.
    private var sideways: [Int: ScrollMotion] = [:]
    /// The row the gesture under way scrolls sideways (nil: the list), decided by its first move.
    private var sidewaysRow: Int?, gestureDecided = false

    /// Row `index`'s content where it is now: its rectangle, or, wider than the list, as wide as it is and moved by how far
    /// it is scrolled sideways.
    public func contentRect(ofRow index: Int) -> CGRect {
        let rect = rect(ofRow: index)
        guard let width = contentWidthOfRow?(index), width > rect.width else { return rect }
        let offset = min(sideways[index]?.offset ?? 0, width - rect.width + rect.width / 8) // a narrower list since: in reach
        return CGRect(x: rect.minX - offset, y: rect.minY, width: width, height: rect.height)
    }

    /// A trackpad's event for a row that scrolls sideways: true when taken, nil when it is the list's.
    private func scrollSideways(at point: CGPoint, event: NSEvent) -> Bool? {
        let phased = event.phase != [] || event.momentumPhase != []
        if event.phase == .began || event.phase == .mayBegin || !phased { (sidewaysRow, gestureDecided) = (nil, false) }
        if !gestureDecided, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            gestureDecided = true
            if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), let row = row(at: point), let width = contentWidthOfRow?(row),
               width > rect(ofRow: row).width {
                sidewaysRow = row
            }
        }
        guard let row = sidewaysRow, let width = contentWidthOfRow?(row) else { return nil }
        let motion = sideways[row] ?? {
            let made = ScrollMotion(axis: .horizontal)
            made.onStep = { [weak self] in self?.setNeedsFrame() }
            sideways[row] = made
            return made
        }()
        _ = motion.scroll(event, maxOffset: max(width - frame.width, 0), length: frame.width, line: rowHeight, canvas: canvas)
        rehover()
        setNeedsFrame()
        return true // a mostly-down move within a sideways gesture is the gesture's: the list stays
    }

    /// How far row `index` is scrolled sideways.
    public func sidewaysOffset(ofRow index: Int) -> CGFloat { sideways[index]?.offset ?? 0 }

    // MARK: The mouse

    public override func hover(at point: CGPoint?) {
        pointer = point
        rehover()
        super.hover(at: point)
    }

    /// The row and region under the pointer, again: a scroll, or rows changed, move them under a pointer standing still.
    /// The list does it itself after those; a host that changes what its regions are calls it.
    public func rehover() {
        let now = pointer.flatMap(row(at:))
        let region = now.flatMap { row in pointer.flatMap { region(at: $0, in: row) } }
        let regionChanged = regionTracking.hover(region, key: now)
        if now != hovered || regionChanged {
            if now != hovered { onHover(now) }
            hovered = now
            setNeedsFrame()
        }
        if toolTip != nil || regions != nil, let canvas {
            let tip = region?.toolTip ?? pointer.flatMap { point in now.flatMap { toolTip?($0, point) } }
            if canvas.toolTip != tip { canvas.toolTip = tip } // set again only when it changes: that starts its wait anew
        }
    }

    /// The region of row `row` at `point`, the last given where they overlap.
    /// The region of row `row` at `point` that is drawn with the pointer at `seen` (where it is now, unless said).
    private func region(at point: CGPoint, in row: Int, seen: CGPoint?? = nil) -> RowRegion? {
        let rect = rect(ofRow: row)
        return regions.flatMap { RegionTracking.region(in: $0(row, contentRect(ofRow: row)), at: point, seen: seen ?? point, area: rect) }
    }

    public override func mouseDown(at point: CGPoint, event: NSEvent) -> Bool {
        if scrollerVisible, knob.insetBy(dx: -3, dy: 0).contains(point) {
            scrollerDrag = (point.y, offset)
            return true
        }
        // Judged by what was drawn (the pointer where it was before: a region shown on hover is not there for a click
        // that brought the window forward), then the hover as it is at the click.
        let seen = pointer
        pointer = point
        rehover()
        let row = row(at: point)
        if let row, case let down = regionTracking.down(region(at: point, in: row, seen: seen), key: row), down.taken {
            pressed = nil // the region's: the row is not selected, clicked or dragged
            setNeedsFrame()
            down.press?(event)
            return true
        }
        guard selectable else {
            pressed = row.map { ($0, point, false) }
            return row != nil
        }
        let flags = event.modifierFlags
        guard let row else {
            if !flags.contains(.command) && !flags.contains(.shift) { choose([], anchor: nil) } // the empty part: none
            pressed = nil
            return true
        }
        var collapse = false
        if flags.contains(.command), allowsMultipleSelection {
            var rows = selection
            if rows.contains(row) { rows.remove(row) } else { rows.insert(row) }
            choose(rows, anchor: row)
        } else if flags.contains(.shift), allowsMultipleSelection, let anchor {
            choose(IndexSet(integersIn: min(anchor, row)...max(anchor, row)), anchor: anchor)
        } else if selection.contains(row) {
            collapse = true // kept until the mouse comes up: the selection may be dragged
        } else {
            choose([row], anchor: row)
        }
        pressed = (row, point, collapse)
        return true
    }

    public override func mouseDragged(at point: CGPoint, event: NSEvent) -> Bool {
        if let drag = scrollerDrag {
            let track = frame.height - 2 * Self.scrollerMargin - knob.height
            if track > 0 { scroll(to: drag.offset + (point.y - drag.start) / track * maxOffset) }
            showScroller()
            return true
        }
        if let press = regionTracking.pressed {
            if regionTracking.dragged(region(at: point, in: press.key)) { setNeedsFrame() }
            return true
        }
        guard let pressed, let dragItems, hypot(point.x - pressed.at.x, point.y - pressed.at.y) > 3, let canvas else { return pressed != nil }
        let rows = selectable && selection.contains(pressed.row) ? selection : IndexSet(integer: pressed.row)
        if !selection.contains(pressed.row) { choose(rows, anchor: pressed.row) }
        self.pressed = nil
        let items = dragItems(rows)
        guard !items.isEmpty else { return true }
        var rects = rows.map(rect(ofRow:)), images: [NSImage?] = []
        if let image = dragImage?(rows) { // the chip under the pointer, where the drag began
            rects[0] = CGRect(x: pressed.at.x - image.size.width / 2, y: pressed.at.y - image.size.height / 2,
                              width: image.size.width, height: image.size.height)
            images = [image]
        }
        canvas.beginDrag(items, from: rects, images: images, event: event)
        return true
    }

    public override func mouseUp(at point: CGPoint, event: NSEvent) -> Bool {
        if scrollerDrag != nil {
            scrollerDrag = nil
            showScroller()
            return true
        }
        if let press = regionTracking.pressed {
            let run = regionTracking.up(region(at: point, in: press.key))
            setNeedsFrame()
            run?(event)
            return true
        }
        defer { pressed = nil }
        guard let pressed else { return selectable }
        if pressed.collapse, row(at: point) == pressed.row { choose([pressed.row], anchor: pressed.row) }
        guard row(at: point) == pressed.row else { return selectable }
        if selectable, event.clickCount == 2 { onOpen(selection) }
        onClick(pressed.row, event)
        return true
    }

    public override func menu(at point: CGPoint, event: NSEvent) -> NSMenu? {
        let seen = pointer
        pointer = point
        rehover()
        if let row = row(at: point), let menu = region(at: point, in: row, seen: seen)?.menu { return menu() }
        guard let row = row(at: point) else {
            menuRows = []
            return menuForRows([])
        }
        // The whole selection when the row is in it, else that row alone, as a table's menu chooses.
        menuRows = selection.contains(row) ? selection : IndexSet(integer: row)
        setNeedsFrame()
        return menuForRows(menuRows)
    }

    /// The context menu closed: the clicked row is no longer outlined.
    public override func menuClosed() {
        guard !menuRows.isEmpty else { return }
        menuRows = []
        setNeedsFrame()
    }

    // MARK: The keys

    public override func key(_ event: NSEvent) -> Bool {
        if onKey(event) { return true }
        guard selectable, rowCount > 0 else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let extend = flags.contains(.shift) && allowsMultipleSelection
        switch event.specialKey {
        case .upArrow?, .downArrow?:
            let step = event.specialKey == .upArrow ? -1 : 1
            let from = (step < 0 ? selection.first : selection.last) ?? (step < 0 ? rowCount : -1)
            let to = min(max(from + step, 0), rowCount - 1)
            if extend, let anchor {
                choose(IndexSet(integersIn: min(anchor, to)...max(anchor, to)), anchor: anchor)
            } else {
                choose([to], anchor: to)
            }
            reveal(to)
            return true
        case .home?: scroll(to: 0); return true
        case .end?: scroll(to: maxOffset); return true
        case .pageUp?: scroll(to: offset - frame.height); return true
        case .pageDown?: scroll(to: offset + frame.height); return true
        default: break
        }
        if flags == .command, event.charactersIgnoringModifiers == "a", allowsMultipleSelection {
            choose(IndexSet(integersIn: 0..<rowCount), anchor: 0)
            return true
        }
        // Typing a name's first letters goes to it, as in a table: what is typed within a second is one name.
        if flags.isEmpty, let typed = event.characters, !typed.isEmpty,
           typed.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(.punctuationCharacters).contains($0) }) {
            let now = event.timestamp
            self.typed = now - typedAt < 1 ? self.typed + typed : typed
            typedAt = now
            let prefix = self.typed.lowercased()
            if let row = (0..<rowCount).first(where: { typeSelectLabel($0)?.lowercased().hasPrefix(prefix) == true }) {
                choose([row], anchor: row)
                reveal(row)
            }
            return true
        }
        return false
    }

    // MARK: Dropping in

    public override func drop(_ phase: DropPhase, _ info: any NSDraggingInfo, at point: CGPoint) -> NSDragOperation {
        guard let onDrop else { return super.drop(phase, info, at: point) }
        return onDrop(phase, info, phase == .exited ? nil : row(at: point), point)
    }

    // MARK: Accessibility

    /// Each row in view VoiceOver reads, then each of its regions that has a label (whether the row has one or not).
    public override func accessibilityElements(in view: NSView) -> [Any] {
        var elements: [Any] = []
        for index in visibleRows {
            let rowRect = rect(ofRow: index)
            if let label = accessibilityLabel(index) {
                let actions = (accessibilityActions?(index) ?? []).map { action in
                    NSAccessibilityCustomAction(name: action.name) {
                        MainActor.assumeIsolated { action.run() } // AppKit asks on the main thread
                        return true
                    }
                }
                let selected = accessibilitySelected?(index) ?? (selectable || selection.contains(index) ? selection.contains(index) : nil)
                let element = CanvasAccessibilityElement(
                    view: view, frame: CanvasAccessibilityElement.inParent(rowRect.intersection(frame), of: view),
                    role: accessibilityRole?(index) ?? (selectable ? .row : .button), label: label, value: accessibilityValue?(index),
                    selected: selected, actions: actions,
                    press: { [weak self] in
                        guard let self else { return }
                        if let onAccessibilityPress { return onAccessibilityPress(index) }
                        guard let event = CanvasAccessibilityElement.click() else { return }
                        choose([index], anchor: index)
                        onClick(index, event)
                    },
                    showMenu: { [weak self, weak view] in
                        guard let self, let view else { return false }
                        return showMenu(ofRow: index, in: view)
                    })
                element.focused = { [weak self] in self?.reveal(index) } // VoiceOver came to a row half out of view
                elements.append(element)
            }
            if let regions {
                elements += RegionTracking.accessibilityElements(regions(index, contentRect(ofRow: index)), in: view, clip: rowRect.intersection(frame))
            }
        }
        return elements
    }

    /// VoiceOver's Show Menu on a row: its menu, as a right click on it would open it, under the row.
    private func showMenu(ofRow index: Int, in view: NSView) -> Bool {
        menuRows = selection.contains(index) ? selection : IndexSet(integer: index)
        defer { menuClosed() }
        guard let menu = menuForRows(menuRows) else { return false }
        setNeedsFrame()
        let row = rect(ofRow: index)
        return menu.popUp(positioning: nil, at: CGPoint(x: row.minX, y: row.maxY), in: view)
    }
}

/// A list's scroller knob over its canvas (`ListElement.overscan`): drawn by Core Animation, clicked through to the canvas.
@MainActor
final class KnobView: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override func hitTest(_: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
}
