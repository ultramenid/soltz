// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzWorkspace
import SwiftUI

/// The strip of tabs drawn on the canvas (docs/gpu-interface.md), in the bar's glass capsule: each tab its state (Close under the pointer, the pin, the agent's mark, a dot), its kind's symbol and
/// its title, the tab shown on a pill that glides to it; scrolled sideways with fades where tabs are hidden past an end;
/// clicked, closed, pinned, dragged out and dropped on as the chips were. The capsule's glass, the "+" and the rest of
/// the bar stay SwiftUI's.
struct TabStripCanvas: View {
    @Environment(Workspace.self) private var workspace
    /// The bar's row, whose width says the strip's room.
    let row: TabStripRow
    /// The titles are shortened: the tabs would not fit the strip otherwise.
    @ViewState private var compact = false

    var body: some View {
        let tabs = workspace.tabs
        let chips = tabs.enumerated().map { index, tab in Self.chip(tab, number: index + 1, workspace) }
        TabStripView(chips: chips, shown: workspace.layout.activeSplitTabId, dropTarget: workspace.dropTarget, compact: compact,
                     row: row, workspace: workspace) { fullOverflows, overflows in
            // As the chips' strip did, but full titles come back only when they fit: else the two flipped for ever.
            if overflows, !compact { compact = true } else if !fullOverflows, compact, tabs.count <= 4 { compact = false }
        }
        // Its size is taken at once, not stepped by the bar's motion: each step was a new Metal drawable. The chips glide
        // and fade on the canvas themselves.
        .transaction { $0.animation = nil }
    }

    /// What a tab's chip shows.
    static func chip(_ tab: SplitTab, number: Int, _ workspace: Workspace) -> TabStripElement.Chip {
        let session = tab.root.findLeaf(tab.activePaneId).flatMap { workspace.sessions[$0.sessionId] }
        let files = session?.showsFiles == true
        let host = workspace.name(of: workspace.key(of: tab))
        // A folder's name says little without its host's: the strip holds every host's tabs. This Mac's need none.
        let folder = files || session.map { $0.args != nil && $0.name == nil && $0.titleFolder != nil } == true
        let title = folder && tab.name == nil ? "\(host) · \(workspace.title(of: tab))" : workspace.title(of: tab)
        return .init(id: tab.id, number: number, title: title, host: host, pinned: workspace.isPinned(tab), ended: workspace.hasEnded(tab),
                     agent: workspace.agent(in: tab.root.sessionIds), program: workspace.program(in: tab.root.sessionIds),
                     symbol: session.flatMap { files || $0.web != nil || $0.editor != nil ? $0.symbol : nil },
                     dragSymbol: session?.symbol ?? "terminal", filesMenu: session?.args != nil && !files)
    }
}

private struct TabStripView: NSViewRepresentable {
    let chips: [TabStripElement.Chip]
    let shown: String?
    let dropTarget: String?
    let compact: Bool
    let row: TabStripRow
    let workspace: Workspace
    let overflow: (_ full: Bool, _ now: Bool) -> Void

    func makeNSView(context _: Context) -> CanvasView {
        let view = CanvasView() ?? CanvasView(renderer: nil)!
        view.root = TabStripElement(workspace: workspace)
        view.acceptsDrops(of: [Dragged.pasteboardType])
        return view
    }

    func updateNSView(_ view: CanvasView, context _: Context) {
        guard let strip = view.root as? TabStripElement else { return }
        strip.overflow = overflow
        row.strip = strip
        strip.update(chips: chips, shown: shown, dropTarget: dropTarget, compact: compact)
    }

    /// As wide as its tabs while they fit, else as wide as it is let be: it scrolls.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CanvasView, context _: Context) -> CGSize? {
        let content = TabStripElement.contentWidth(chips, shown: shown, compact: compact)
        let width = proposal.width.map { min($0, content) } ?? content
        return CGSize(width: width, height: proposal.height ?? Theme.tabPill)
    }
}

/// The bar's row (`BottomBar`'s stack), told its width as it is laid out; the strip reads its room from it.
@MainActor
final class TabStripRow {
    static let spacing: CGFloat = 6, padding: CGFloat = 3, endLeast: CGFloat = 12
    var width: CGFloat? {
        didSet { if width != oldValue { strip?.reconsider() } }
    }
    fileprivate weak var strip: TabStripElement? {
        didSet { strip?.row = self }
    }
}

/// The strip itself: the chips laid out from the left, 2 apart, scrolled by `scroll`; their parts are the regions of
/// a `RegionsElement` (a chip, and its Close while it is not pinned) that paints them all.
@MainActor
final class TabStripElement: Element {
    struct Chip: Equatable {
        let id: String
        let number: Int
        let title: String
        let host: String
        let pinned: Bool
        let ended: Bool
        let agent: TerminalSession.Agent?
        let program: String?
        /// A files, web or editor tab's symbol before its title; nil for a terminal.
        let symbol: String?
        let dragSymbol: String
        /// Its menu has Open Its Files.
        let filesMenu: Bool
    }

    // MARK: Measures (SwiftUI's chips had them)

    static let leading: CGFloat = 7, trailing: CGFloat = 11, gap: CGFloat = 5, spacing: CGFloat = 2, least: CGFloat = 64
    static let slot = AgentMark.side(9)
    static let symbolSize: CGFloat = 9

    static func font(shown: Bool) -> NSFont { .systemFont(ofSize: 10, weight: shown ? .semibold : .medium) }

    private static var titles: [String: TextLayout] = [:]
    private static var symbolWidths: [String: CGFloat] = [:]

    /// The title as drawn: one line, cut at its end past `width`.
    static func title(_ chip: Chip, shown: Bool, width: CGFloat) -> TextLayout {
        let primary = shown && !chip.ended
        let key = "\(chip.title)\u{0}\(shown)\u{0}\(primary)\u{0}\(width)"
        if let have = titles[key] { return have }
        if titles.count > 1000 { titles.removeAll(keepingCapacity: true) }
        let made = TextLayout(chip.title, font: font(shown: shown), color: primary ? .labelColor : .secondaryLabelColor, width: width,
                              truncation: .tail)
        titles[key] = made
        return made
    }

    static func symbolWidth(_ name: String) -> CGFloat {
        if let have = symbolWidths[name] { return have }
        let width = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: symbolSize, weight: .regular))?.size.width ?? symbolSize
        symbolWidths[name] = width
        return width
    }

    /// The title's width in the chip: as long as it is, or, cut, the whole of its room. (`Text.frame(maxWidth:)`
    /// `.fixedSize()` is as wide as the title's full length allows, its cut text centred in it.)
    static func titleBox(_ chip: Chip, shown: Bool, compact: Bool) -> CGFloat {
        let room = titleRoom(shown: shown, compact: compact)
        // Its advance to the pixel, as SwiftUI lays a title out: `size` is whole points, a point's drift a chip.
        return title(chip, shown: shown, width: .greatestFiniteMagnitude).advance > room ? room
            : title(chip, shown: shown, width: room).advance(scale: scale)
    }

    /// The window's pixels a point, which SwiftUI rounds a text's advance to (set as the strip is laid out).
    static var scale: CGFloat = 2

    /// The title's room: the tab shown reads in full.
    static func titleRoom(shown: Bool, compact: Bool) -> CGFloat { shown || !compact ? Theme.tabTitle : Theme.tabTitleShort }

    static func width(_ chip: Chip, shown: Bool, compact: Bool) -> CGFloat {
        let symbol = chip.symbol.map { symbolWidth($0) + gap } ?? 0
        let title = titleBox(chip, shown: shown, compact: compact)
        return max(least, leading + slot + gap + symbol + title + trailing)
    }

    static func contentWidth(_ chips: [Chip], shown: String?, compact: Bool) -> CGFloat {
        let widths = chips.map { width($0, shown: $0.id == shown, compact: compact) }
        return widths.reduce(0, +) + spacing * CGFloat(max(chips.count - 1, 0))
    }

    // MARK: State

    private weak var workspace: Workspace?
    private(set) var chips: [Chip] = []
    private(set) var shown: String?
    private var dropTarget: String?
    private(set) var compact = false
    /// Told after each layout whether the tabs overflow the room the bar gives them with full titles, and as they are.
    var overflow: (_ full: Bool, _ now: Bool) -> Void = { _, _ in }
    /// The bar's row, as wide as it is laid out.
    fileprivate(set) weak var row: TabStripRow?
    /// The most the bar gives the strip: its row less what the rest of it takes at its least. Not what SwiftUI proposes
    /// it: it hugs its tabs, and a proposal is as often its own width again, the width it had or a step of the capsule's
    /// motion as the room, and the titles stayed short.
    var room: CGFloat? {
        guard let width = row?.width, let workspace else { return nil }
        let status = workspace.activeSession.flatMap(workspace.status(of:)) != nil
        let plus = workspace.plusFrame.width > 0 ? workspace.plusFrame.width : Theme.tabBar
        // The capsule's padding, then "+", the end's least and the status (squeezed to nothing), 6 apart.
        return width - 2 * TabStripRow.padding - TabStripRow.spacing - plus - TabStripRow.spacing - TabStripRow.endLeast
            - (status ? TabStripRow.spacing : 0)
    }

    /// Each chip where it is going, in the content's coordinates (x from the first chip's left).
    private(set) var targets: [String: CGRect] = [:]
    private var places: [String: SoltzCanvas.Spring<CGRect>] = [:]
    private var opacities: [String: SoltzCanvas.Spring<CGFloat>] = [:]
    private var hovers: [String: SoltzCanvas.Spring<CGFloat>] = [:]
    /// Chips closed, fading where they were.
    private var leaving: [(chip: Chip, rect: CGRect)] = []
    private let pill = SoltzCanvas.Spring<CGRect>(.zero)
    /// The tint mark before the chip a drag is over (`dropTarget`): it fades in and out.
    private let mark = SoltzCanvas.Spring<CGFloat>(0)
    private var marked: String?
    private var pillShown = false
    let scroller = ScrollMotion(axis: .horizontal)
    private let revealing = SoltzCanvas.Spring<CGFloat>(0)
    private var revealOwed = true
    /// When each chip's agent began or stopped asking: its mark bounces once.
    private var bounces: [String: CFTimeInterval] = [:]
    private(set) var hovered: String?
    private var pointer: CGPoint?
    private var springLoad: Task<Void, Never>?
    private var dropSequence: Int?
    private var dropped: Dragged?
    let parts = RegionsElement()

    /// `Theme.motion`'s spring, or none (Reduce Motion, test runs): values jump.
    private static var response: Double? { Theme.motion == nil ? nil : 0.3 }

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init()
        children = [parts]
        scroller.bouncesWhenContentFits = false
        scroller.onStep = { [weak self] in self?.moved() }
        for spring in [pill] { spring.onChange = { [weak self] _ in self?.setNeedsFrame() } }
        mark.onChange = { [weak self] _ in self?.setNeedsFrame() }
        revealing.onChange = { [weak self] offset in
            guard let self else { return }
            // Within the strip as it is now: aimed while it was narrower, it went on past the end once it was wide.
            scroller.offset = min(max(offset, 0), maxOffset)
            moved()
        }
        parts.regions = { [weak self] in self?.regions() ?? [] }
        parts.paint = { [weak self] _, state, scene, paint in self?.paintChips(state, &scene, paint) }
        parts.onClick = { [weak self] point, _ in
            guard let self, let id = chip(at: point) else { return }
            self.workspace?.activate(id)
        }
        parts.drag = { [weak self] point in self?.drag(at: point) }
    }

    private func go<Value>(_ spring: SoltzCanvas.Spring<Value>, _ target: Value) {
        spring.response = Self.response
        spring.move(to: target, in: canvas)
    }

    // MARK: Updates

    func update(chips: [Chip], shown: String?, dropTarget: String?, compact: Bool) {
        if dropTarget != self.dropTarget {
            self.dropTarget = dropTarget
            let prefix = Workspace.key("")
            if let key = dropTarget, key.hasPrefix(prefix) {
                if marked != String(key.dropFirst(prefix.count)) { mark.jump(to: 0) } // another chip's: from none
                marked = String(key.dropFirst(prefix.count))
                go(mark, 1)
            } else {
                go(mark, 0)
            }
            setNeedsFrame()
        }
        guard chips != self.chips || shown != self.shown || compact != self.compact else { return }
        let old = self.chips, oldShown = self.shown
        (self.chips, self.shown, self.compact) = (chips, shown, compact)
        // Its mark bounces as an agent starts or stops asking.
        if Self.response != nil {
            for chip in chips {
                guard let before = old.first(where: { $0.id == chip.id }), (before.agent == .asking) != (chip.agent == .asking) else { continue }
                bounces[chip.id] = CACurrentMediaTime()
                canvas?.animate { [weak self] now in
                    guard let self, let began = bounces[chip.id] else { return false }
                    setNeedsFrame()
                    if now - began > Self.bounceLength { bounces[chip.id] = nil }
                    return bounces[chip.id] != nil
                }
            }
        }
        // Closed: fades where it was.
        let ids = Set(chips.map(\.id))
        for chip in old where !ids.contains(chip.id) {
            let rect = places[chip.id]?.value ?? targets[chip.id] ?? .zero
            (places[chip.id], hovers[chip.id], targets[chip.id]) = (nil, nil, nil)
            guard Self.response != nil, let fade = opacities.removeValue(forKey: chip.id) else { opacities[chip.id] = nil; continue }
            leaving.append((chip, rect))
            leavingFades[chip.id] = fade
            fade.onChange = { [weak self] value in
                guard let self else { return }
                if value <= 0.001 {
                    leaving.removeAll { $0.chip.id == chip.id }
                    leavingFades[chip.id] = nil
                }
                setNeedsFrame()
            }
            go(fade, 0)
        }
        // Each chip to its place: a new one fades in there, the rest glide.
        var x: CGFloat = 0
        for chip in chips {
            let rect = CGRect(x: x, y: 0, width: Self.width(chip, shown: chip.id == shown, compact: compact), height: Theme.tabPill)
            targets[chip.id] = rect
            x = rect.maxX + Self.spacing
            if let place = places[chip.id] {
                go(place, rect)
            } else {
                let place = SoltzCanvas.Spring<CGRect>(rect)
                place.onChange = { [weak self] _ in
                    self?.rehover()
                    self?.setNeedsFrame()
                }
                places[chip.id] = place
                let fade = SoltzCanvas.Spring<CGFloat>(old.isEmpty ? 1 : 0)
                fade.onChange = { [weak self] _ in self?.setNeedsFrame() }
                opacities[chip.id] = fade
                go(fade, 1)
            }
        }
        // The pill glides to the tab shown; it comes in place when there was none.
        if let shown, let rect = targets[shown] {
            if pillShown { go(pill, rect) } else { pill.jump(to: rect) }
            pillShown = true
        } else {
            pillShown = false
        }
        if shown != oldShown || old.isEmpty { revealOwed = true }
        rehover()
        canvas?.needsLayout = true
        setNeedsFrame()
    }

    /// The fades at the ends, while tabs are hidden past one: as far as the tabs are scrolled past it, up to
    /// `Theme.tabFade`, so a fade comes in with the scroll itself (a spring of its own was left part-way where frames
    /// did not come, and dimmed the first chip).
    var fading: (leading: CGFloat, trailing: CGFloat) {
        (min(max(scroller.offset, 0), Theme.tabFade), min(max(contentWidth - frame.width - scroller.offset, 0), Theme.tabFade))
    }

    var contentWidth: CGFloat { (chips.last.flatMap { targets[$0.id]?.maxX }) ?? 0 }
    var maxOffset: CGFloat { max(0, contentWidth - frame.width) }

    override func place(in rect: CGRect) {
        super.place(in: rect)
        if let scale = canvas?.window?.backingScaleFactor, scale != Self.scale {
            Self.scale = scale
            DispatchQueue.main.async { [weak self] in // the chips' widths again, at this scale
                guard let self else { return }
                let chips = self.chips
                self.chips = []
                update(chips: chips, shown: shown, dropTarget: dropTarget, compact: compact)
            }
        }
        // Past its end now (tabs closed, titles longer): back within it at once, whatever was moving it there.
        if scroller.offset > maxOffset || (scroller.offset < 0 && !scroller.springing) {
            revealing.stop()
            scroller.stop()
            scroller.offset = min(max(scroller.offset, 0), maxOffset)
        }
        if revealOwed { reveal() }
        reconsider()
    }

    /// Whether the tabs overflow the room, with full titles and as they are: told after each layout and each change of
    /// the bar's width.
    func reconsider() {
        let room = room ?? frame.width
        let full = Self.contentWidth(chips, shown: shown, compact: false) > room + 1, now = contentWidth > room + 1
        let overflow = overflow
        DispatchQueue.main.async { overflow(full, now) } // SwiftUI's state is not changed while it lays out
    }

    /// The tab shown (or `id`) in view, scrolled as little as that takes.
    func reveal(_ id: String? = nil) {
        guard frame.width > 0, let id = id ?? shown, let rect = targets[id] else { return }
        if id == shown { revealOwed = false }
        let offset = scroller.offset
        let to = rect.minX < offset ? rect.minX : rect.maxX > offset + frame.width ? rect.maxX - frame.width : offset
        let target = min(max(to, 0), maxOffset)
        guard target != offset else { return }
        scroller.stop()
        revealing.jump(to: offset)
        go(revealing, target)
    }

    /// The offset moved: the fades, and the chip under a pointer standing still.
    private func moved() {
        if let pointer { hover(at: pointer) }
        setNeedsFrame()
    }


    // MARK: Where things are

    /// A chip's rectangle in the canvas, where it is now.
    func rect(of id: String) -> CGRect? {
        guard let rect = places[id]?.value ?? targets[id] else { return nil }
        return rect.offsetBy(dx: frame.minX - scroller.offset, dy: frame.minY)
    }

    /// The chip at `point`, the gaps' halves its neighbours'.
    func chip(at point: CGPoint) -> String? {
        guard frame.contains(point) else { return nil }
        return chips.first { rect(of: $0.id)?.insetBy(dx: -Self.spacing / 2, dy: 0).contains(point) == true }?.id
    }

    /// Its state and Close: in the slot at its left.
    func slot(of id: String) -> CGRect? {
        rect(of: id).map { CGRect(x: $0.minX + Self.leading, y: $0.midY - Self.slot / 2, width: Self.slot, height: Self.slot) }
    }

    private func toolTip(_ chip: Chip) -> String { chip.ended ? "\(chip.host) — \(chip.title) — ended" : "\(chip.host) — \(chip.title)" }

    private func regions() -> [RowRegion] {
        chips.flatMap { chip -> [RowRegion] in
            guard let rect = rect(of: chip.id), rect.intersects(frame) else { return [] }
            let menu: @MainActor () -> NSMenu? = { [weak self] in self?.menu(for: chip.id) }
            var parts = [RowRegion(id: chip.id, rect: rect.insetBy(dx: -Self.spacing / 2, dy: 0), toolTip: toolTip(chip), menu: menu)]
            // The agent's mark has its own tip (`AgentMark`'s help); Close, after it, wins while the pointer is on the chip.
            if !chip.pinned, !chip.ended, let agent = chip.agent, let slot = slot(of: chip.id) {
                parts.append(RowRegion(id: "mark:" + chip.id, rect: slot, toolTip: "\(chip.program ?? "Agent"): \(agent.rawValue)", menu: menu))
            }
            // Close only while it shows, under the pointer: a click to show a tab must not end its sessions.
            if !chip.pinned, chip.id == hovered, let slot = slot(of: chip.id) {
                parts.append(RowRegion(id: "close:" + chip.id, rect: slot, toolTip: toolTip(chip), press: { [weak self] _ in
                    self?.workspace?.closeTab(chip.id)
                }, menu: menu))
            }
            return parts
        }
    }

    // MARK: The mouse

    /// The chip under a pointer standing still, again: the chips moved under it.
    private func rehover() {
        if let pointer { hover(at: pointer) }
    }

    override func hover(at point: CGPoint?) {
        pointer = point
        let now = point.flatMap(chip(at:))
        let was = hovered
        hovered = now // before the regions are asked again: its Close is one of them
        super.hover(at: point)
        guard now != was else { return }
        if let was, let spring = hovers[was] { go(spring, 0) }
        if let now {
            let spring = hovers[now] ?? {
                let made = SoltzCanvas.Spring<CGFloat>(0)
                made.onChange = { [weak self] _ in self?.setNeedsFrame() }
                hovers[now] = made
                return made
            }()
            go(spring, 1)
        }
        setNeedsFrame()
    }

    override func scroll(at point: CGPoint, event: NSEvent) -> Bool {
        guard frame.contains(point) else { return false }
        revealing.stop()
        guard scroller.scroll(event, maxOffset: maxOffset, length: frame.width, line: 16, canvas: canvas) else { return false }
        moved()
        return true
    }

    func menu(for id: String) -> NSMenu? {
        guard let chip = chips.first(where: { $0.id == id }) else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ run: @escaping @MainActor () -> Void) {
            let action = MenuAction(run)
            let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
            (item.target, item.representedObject) = (action, action) // the item keeps it: a target is not retained
            menu.addItem(item)
        }
        if chip.filesMenu {
            add("Open Its Files") { [weak self] in
                guard let workspace = self?.workspace, let tab = workspace.layout.splitTabs.first(where: { $0.id == id }) else { return }
                workspace.showFiles(for: tab.root.findLeaf(tab.activePaneId).flatMap { workspace.sessions[$0.sessionId] })
            }
        }
        add(chip.pinned ? "Unpin Tab" : "Pin Tab") { [weak self] in self?.workspace?.togglePin(id) }
        add("Close Tab") { [weak self] in self?.workspace?.closeTab(id) }
        return menu
    }

    // MARK: Dragging out and dropping in

    /// What dragging a chip carries: the tab, as the app's own drags carry it (`PaneDrop` reads it), and its chip.
    static func pasteboardItem(for id: String) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        if let data = try? JSONEncoder().encode(Dragged(kind: .tab, id: id)) { item.setData(data, forType: Dragged.pasteboardType) }
        return item
    }

    private func drag(at point: CGPoint) -> CanvasDrag? {
        guard let id = chip(at: point), let chip = chips.first(where: { $0.id == id }), let view = canvas else { return nil }
        var image: NSImage?
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let renderer = ImageRenderer(content: DragChip(title: chip.title, systemImage: chip.dragSymbol).environment(\.colorScheme, dark ? .dark : .light))
            renderer.scale = view.window?.backingScaleFactor ?? 2
            image = renderer.nsImage
        }
        let size = image?.size ?? CGSize(width: 1, height: 1)
        // The chip starts at the pointer, centred on it; whoever takes it may copy, move or take it as it likes.
        return CanvasDrag(items: [Self.pasteboardItem(for: id)], image: image,
                          frame: CGRect(x: point.x - 8, y: point.y - size.height / 2, width: size.width, height: size.height),
                          operation: [.copy, .move, .generic])
    }

    override func drop(_ phase: DropPhase, _ info: any NSDraggingInfo, at point: CGPoint) -> NSDragOperation {
        if dropSequence != info.draggingSequenceNumber {
            dropSequence = info.draggingSequenceNumber
            dropped = info.draggingPasteboard.data(forType: Dragged.pasteboardType).flatMap { try? JSONDecoder().decode(Dragged.self, from: $0) }
        }
        let over = phase == .exited ? nil : dropped == nil ? nil : chip(at: point)
        guard phase == .performed else {
            target(over)
            return over == nil ? [] : [.copy, .move, .generic].first(where: info.draggingSourceOperationMask.contains) ?? .generic
        }
        // On the chip marked: held there, its tab came on screen and the strip may have scrolled under the pointer.
        let marked = targetId
        target(nil)
        guard let drag = dropped, let over = marked ?? over, let workspace else { return [] }
        // A tab dropped here takes this place, before this one; a sidebar row opens its tab.
        let taken = workspace.dropped(drag, before: over)
        Workspace.drags.notice("a \(drag.kind.rawValue, privacy: .public) dropped on a tab: \(taken ? "taken" : "refused", privacy: .public)")
        return taken ? [.copy, .move, .generic].first(where: info.draggingSourceOperationMask.contains) ?? .generic : []
    }

    /// The drag is over chip `id`, or none: its mark before it, and held there it comes on screen.
    func target(_ id: String?) {
        guard let workspace else { return }
        let key = id.map(Workspace.key)
        if key == workspace.dropTarget, key != nil { return }
        springLoad?.cancel()
        springLoad = nil
        if let set = targetSet, workspace.dropTarget == set { workspace.dropTarget = nil } // ours; another's is left alone
        (targetSet, targetId) = (key, id)
        if let key {
            workspace.dropTarget = key
            // Held over a tab, a drag brings it on screen: the drop can go on to one of its panes.
            springLoad = Task { [weak workspace] in
                try? await Task.sleep(for: .milliseconds(Theme.springLoad))
                guard !Task.isCancelled, let workspace, let id else { return }
                if workspace.dropTarget == key, workspace.layout.activeSplitTabId != id { workspace.activate(id) }
            }
        }
    }

    /// The `dropTarget` this strip set last, and its chip.
    private var targetSet: String?
    private var targetId: String?

    // MARK: VoiceOver

    override func accessibilityElements(in view: NSView) -> [Any] {
        chips.compactMap { chip -> Any? in
            guard let whole = rect(of: chip.id) else { return nil }
            // Every tab is read; one scrolled out of the strip is a sliver at the end it is past.
            let clipped = whole.intersection(frame)
            let rect = !clipped.isEmpty ? clipped
                : CGRect(x: whole.maxX <= frame.minX ? frame.minX : frame.maxX - 1, y: whole.minY, width: 1, height: whole.height)
            let id = chip.id
            let close = NSAccessibilityCustomAction(name: "Close Tab") { [weak self] in
                MainActor.assumeIsolated { self?.workspace?.closeTab(id) }
                return true
            }
            let label = "Tab \(chip.number), \(chip.title)\(chip.ended ? ", ended" : chip.agent.map { ", agent \($0.rawValue)" } ?? "")"
            let element = CanvasAccessibilityElement(view: view, frame: CanvasAccessibilityElement.inParent(rect, of: view), role: .button, label: label,
                                              selected: chip.id == shown, actions: [close],
                                              press: { [weak self] in
                                                  self?.workspace?.activate(id)
                                                  self?.reveal(id)
                                              },
                                              showMenu: { [weak self, weak view] in
                                                  guard let self, let view, let menu = menu(for: id) else { return false }
                                                  return menu.popUp(positioning: nil, at: CGPoint(x: rect.minX, y: rect.maxY), in: view)
                                              })
            // VoiceOver come to a chip scrolled out of the strip brings it into view.
            element.focused = { [weak self] in self?.reveal(id) }
            return element
        }
    }

    // MARK: Painting

    static let bounceLength: CFTimeInterval = 0.34

    /// The mark's size in its bounce: up to 1.3 in 0.12 s, back in 0.22 (`AgentMark`'s keyframes), eased.
    private func bounce(_ id: String) -> CGFloat {
        guard let began = bounces[id] else { return 1 }
        let t = CACurrentMediaTime() - began
        func ease(_ x: Double) -> Double { let x = min(max(x, 0), 1); return x * x * (3 - 2 * x) }
        return CGFloat(t < 0.12 ? 1 + 0.3 * ease(t / 0.12) : 1.3 - 0.3 * ease((t - 0.12) / 0.22))
    }

    private func paintChips(_ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
        scene.pushClip(frame, fade: fading)
        defer { scene.popClip() }
        // The tab shown's pill, gliding under the chips.
        if pillShown {
            let rect = pill.value.offsetBy(dx: frame.minX - scroller.offset, dy: frame.minY)
            scene.shape(rect, radius: rect.height / 2, fill: paint.color(.controlColor))
        }
        for (chip, rect) in leaving {
            paintChip(chip, rect.offsetBy(dx: frame.minX - scroller.offset, dy: frame.minY), opacity: leavingOpacity(chip.id), state, &scene, paint)
        }
        for chip in chips {
            guard let rect = rect(of: chip.id), rect.intersects(frame) else { continue }
            paintChip(chip, rect, opacity: Float(opacities[chip.id]?.value ?? 1), state, &scene, paint)
        }
    }

    /// A closed chip's opacity, stepped by the fade it was given as it left.
    private var leavingFades: [String: SoltzCanvas.Spring<CGFloat>] = [:]
    private func leavingOpacity(_ id: String) -> Float { Float(leavingFades[id]?.value ?? 0) }

    private func paintChip(_ chip: Chip, _ rect: CGRect, opacity: Float, _ state: RowState, _ scene: inout SoltzCanvas.Scene,
                           _ paint: PaintContext) {
        guard opacity > 0 else { return }
        let isShown = chip.id == shown
        let hover = Float(hovers[chip.id]?.value ?? 0)
        // The pointer's pill, behind the rest.
        if !isShown, hover > 0 {
            scene.shape(rect, radius: rect.height / 2, fill: paint.color(.quaternarySystemFill).opacity(hover * opacity))
        }
        let primary = isShown && !chip.ended
        let ink = primary ? NSColor.labelColor : .secondaryLabelColor
        // SwiftUI's `.primary` and `.secondary` as they read on the glass (`CanvasInk`, measured from the captures).
        let inkOpacity = CanvasInk.swiftUI(primary ? .primary : .secondary, paint)
        let symbolInk = CanvasInk.swiftUI(primary ? .primarySymbol : .secondary, paint)
        // The slot: Close under the pointer, else the pin, the agent's mark, or a dot.
        let slot = CGPoint(x: rect.minX + Self.leading + Self.slot / 2, y: rect.midY)
        let closing = chip.pinned ? 0 : hover
        if closing > 0 {
            let pressed = state.pressedRegion == "close:" + chip.id
            scene.symbol("xmark", center: slot, size: 8, weight: .bold,
                         color: paint.color(ink).opacity(symbolInk * closing * opacity * (pressed ? CanvasControls.iconPressedOpacity : 1)),
                         cache: paint.cache, scale: paint.scale)
        }
        let rest = (1 - closing) * opacity
        if rest > 0 {
            if chip.pinned {
                scene.symbol("pin.fill", center: slot, size: 8, color: paint.color(ink).opacity(symbolInk * rest), cache: paint.cache, scale: paint.scale)
            } else if let agent = chip.agent, !chip.ended {
                paintMark(agent, program: chip.program, at: slot, scale: bounce(chip.id), opacity: rest, &scene, paint)
            } else {
                let dot = chip.ended ? paint.color(.tertiaryLabelColor).opacity(CanvasInk.swiftUI(.tertiary, paint)) : CanvasInk.onGlass(.systemGreen, paint)
                scene.shape(CGRect(x: slot.x - 3, y: slot.y - 3, width: 6, height: 6), radius: 3, fill: dot.opacity(rest))
            }
        }
        var x = rect.minX + Self.leading + Self.slot + Self.gap
        if let symbol = chip.symbol {
            let width = Self.symbolWidth(symbol)
            scene.symbol(symbol, center: CGPoint(x: x + width / 2, y: rect.midY), size: Self.symbolSize,
                         color: paint.color(ink).opacity(symbolInk * opacity), cache: paint.cache, scale: paint.scale)
            x += width + Self.gap
        }
        let title = Self.title(chip, shown: isShown, width: Self.titleRoom(shown: isShown, compact: compact))
        x += (Self.titleBox(chip, shown: isShown, compact: compact) - title.advance(scale: paint.scale)) / 2 // a cut title is centred in its room
        // Where SwiftUI centres a line of it (its line box, its baseline at the font's ascent): half a point higher than
        // the line's ascent and descent centred.
        let top = CanvasStrip.top(title, in: rect, font: Self.font(shown: isShown))
        scene.text(title, at: CGPoint(x: x, y: top), cache: paint.cache, scale: paint.scale,
                   appearance: paint.appearance, opacity: inkOpacity * opacity)
        // Where a dragged tab would go: before this one.
        if marked == chip.id, mark.value > 0 {
            let height = Theme.tabPill - 2
            scene.shape(CGRect(x: rect.minX - 3, y: rect.midY - height / 2, width: 3, height: height), radius: 1.5,
                        fill: paint.color(.controlAccentColor).opacity(opacity * Float(mark.value)))
        }
    }

    /// `AgentMark` at 9 points, semibold: at work and asking a badge, its glyph white on the tint or orange; waiting,
    /// the glyph alone, quiet.
    private func paintMark(_ agent: TerminalSession.Agent, program: String?, at center: CGPoint, scale: CGFloat, opacity: Float,
                           _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
        let badge = agent != .waiting
        if badge {
            let side = Self.slot * scale
            scene.shape(CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side), radius: side / 2,
                        fill: (agent == .asking ? CanvasInk.onGlass(.systemOrange, paint) : paint.color(.controlAccentColor)).opacity(opacity))
        }
        // Sizes in half points: a bounce rasterises a handful of them, not one a frame.
        let glyph = ((9 * (badge ? 0.72 : 1) * scale) * 2).rounded() / 2
        let color = badge ? CanvasColor(r: 1, g: 1, b: 1).opacity(opacity) : paint.color(.secondaryLabelColor).opacity(CanvasInk.swiftUI(.secondary, paint) * opacity)
        if agent != .asking, let program, AgentGlyph.image(program) != nil {
            let side = glyph + 1
            scene.image("agent-glyph:\(program)", in: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side),
                        tint: color, cache: paint.cache, scale: paint.scale) { AgentGlyph.image(program) }
        } else {
            scene.symbol(agent == .asking ? "questionmark" : "sparkle", center: center, size: glyph, weight: badge ? .bold : .semibold,
                         color: color, cache: paint.cache, scale: paint.scale)
        }
    }
}
