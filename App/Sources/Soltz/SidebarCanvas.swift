// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzModel
import SwiftUI

/// The sidebar's tree drawn on the canvas (docs/gpu-interface.md): NeedsYou, the groups,
/// their hosts, each host's projects, sessions and live sessions, as `HomeView.section` lays them out, in one list.
/// The rows are made again only when SwiftUI updates the sidebar, and drawn again only when what they show changed;
/// a scroll costs the rows in view. The selection, the search and its keys stay `HomeView`'s.
struct SidebarCanvas: NSViewRepresentable {
    typealias Arranged = (projects: [(project: Project, rows: [SessionRowItem])], loose: [SessionRowItem], live: [LiveRow])

    let workspace: Workspace
    let groups: [(folder: Folder?, title: String?, rows: [HomeRow])]
    let closed: Set<String>
    let byHost: [String: HostSidebarEntry]
    let query: String
    let arrange: ([SessionRowItem], HomeRow) -> Arranged
    @Binding var selection: String?
    let toggle: (String) -> Void
    let focusSearch: () -> Void
    let deleteHost: (Connection) -> Void
    let deleteGroup: (Folder) -> Void
    let regroup: (Connection, String?) -> Void

    enum Kind { case needsHeader, need, needsRule, group, host, project, session, live, placeholder, nothing }

    /// A guide down an open folder: where it is in from the content's left, and whether the row is its first or last.
    struct Guide: Equatable {
        var x: CGFloat
        var first = false, last = false
    }

    /// All a row paints and says: two rows of the same looks draw the same.
    struct Look: Equatable {
        var id: String
        var kind: Kind
        var level = 0
        var height: CGFloat
        var title = ""
        /// A group's count, a host's detail (or its sessions' count), a project's branch, a live session's age, a need's host.
        var detail = ""
        var said = ""
        var symbol = ""
        /// A host's icon in full (a live session), a session's title in full (not ended).
        var strong = false
        /// Open (true) or closed (false); nil: none shown.
        var chevron: Bool?
        /// A host's sessions: live (true) or ended (false); nil: no dot.
        var dot: Bool?
        var count = 1
        var agent: TerminalSession.Agent?
        var program: String?
        /// A project's lines added, removed and files changed; empty when none changed.
        var lines: [Int] = []
        var selected = false
        /// The section a host dropped on it joins: a group's folder id, "" for the hosts in none.
        var zone: String?
        var guides: [Guide] = []
        var tip: String?
        var label: String?
        var value: String?
        /// A need's row: where its text starts and where its mark's middle is, down from its top (`needMetrics`).
        var textTop: CGFloat = 0, markY: CGFloat = 0
    }

    /// What a row stands for, for its clicks, menus and drags.
    enum Ref {
        case none
        case group(Folder)
        case host(HomeRow, [TerminalSession], live: Bool?)
        case project(Project, empty: Bool)
        case session(SessionRowItem, shown: TerminalSession)
        case live(LiveRow)
        case need(TerminalSession)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView() ?? CanvasView(renderer: nil)!
        view.identifier = NSUserInterfaceItemIdentifier("sidebar-canvas")
        let list = ListElement()
        list.showsScroller = true
        let c = context.coordinator
        list.heightOfRow = { [weak c] index in c?.height(index) ?? Theme.sessionRow }
        list.paintRow = { [weak c] index, rect, state, scene, paint in c?.paint(index, rect, state, &scene, paint) }
        list.onClick = { [weak c] index, event in c?.click(index, event) }
        list.onAccessibilityPress = { [weak c] index in c?.press(index) }
        list.regions = { [weak c] index, rect in c?.regions(index, rect) ?? [] }
        list.toolTip = { [weak c] index, _ in c?.look(index)?.tip }
        list.menuForRows = { [weak c] rows in rows.first.flatMap { c?.menu($0) } }
        list.dragItems = { [weak c] rows in rows.first.flatMap { c?.payload($0)?.item }.map { [$0] } ?? [] }
        list.dragImage = { [weak c] rows in rows.first.flatMap { c?.chip($0) } }
        list.onDrop = { [weak c] phase, info, row, _ in c?.drop(phase, info, row) ?? [] }
        list.accessibilityLabel = { [weak c] index in c?.look(index)?.label }
        list.accessibilityRole = { [weak c] index in
            switch c?.look(index)?.kind {
            case .group?: CanvasAccessibilityElement.heading // a group is a header, as `.isHeader` made it
            case .needsHeader?, .placeholder?, .nothing?: .staticText
            default: .button
            }
        }
        list.accessibilityValue = { [weak c] index in c?.look(index)?.value }
        list.accessibilitySelected = { [weak c] index in c?.look(index)?.selected == true }
        list.onVisibleRowsChange = { [weak c] rows in c?.shown(rows) }
        list.onScroll = { [weak c] offset in c?.scrolled(to: offset) }
        list.overscan = 300 // the picture moves as it scrolls, drawn again only as its edge comes near: the canvas is the list alone
        list.bouncesWhenContentFits = false // as `.scrollBounceBehavior(.basedOnSize)`
        list.accessibilityActions = { [weak c] index in c?.actions(index) ?? [] }
        view.acceptsDrops(of: [Dragged.pasteboardType])
        view.root = list
        (c.view, c.list) = (view, list)
        Coordinator.last = c
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard c.list != nil else { return }
        let (looks, refs) = rows()
        c.update(looks, refs, outlined: workspace.dropTarget)
        let renaming = workspace.renaming.flatMap { id in c.session(id) != nil ? id : nil }
        if renaming != c.editing {
            c.stopEditing()
            if let renaming { c.startEditing(renaming) }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CanvasView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    // MARK: The rows, as `HomeView.section` lays them out

    /// The text of a need's row is this wide: the card's content less its padding, the mark's slot and the gap.
    /// An HStack's spacing stands on both sides of its Spacer too: between a row's text and what is at its right there is
    /// the spacing, the Spacer's least length and the spacing again (measured: a session's title ends 12 before Close).
    static let needText = Theme.sidebarWidth - 2 * Theme.rowInset - 2 * (Theme.cardInset - Theme.rowInset) - Theme.treeIcon - 6 - 6

    func rows() -> ([Look], [Ref]) {
        var looks: [Look] = [], refs: [Ref] = []
        func add(_ look: Look, _ ref: Ref = .none) {
            looks.append(look)
            refs.append(ref)
        }
        let needing = query.isEmpty ? workspace.needing : []
        if !needing.isEmpty {
            add(Look(id: "needs", kind: .needsHeader, height: Theme.rowHeight * 0.7, title: "Needs You", label: "Needs You"))
            for session in needing {
                let title = workspace.label(of: session), key = workspace.key(ofSession: session.id)
                let host = key == Workspace.thisMac ? "This Mac" : workspace.name(of: key)
                let said = workspace.told[session.id]?.said ?? ""
                var look = Look(id: "need:" + session.id, kind: .need, height: 0, title: title, detail: host, said: said,
                                agent: session.agent ?? .waiting, program: workspace.program(in: [session.id]),
                                tip: "\(title) on \(host): \(said)", label: "\(title) on \(host) needs you. \(said)")
                (look.height, look.textTop, look.markY) = Self.needMetrics(look)
                add(look, .need(session))
            }
            add(Look(id: "needs-rule", kind: .needsRule, height: 13))
        }
        for group in groups {
            let folder = group.folder, isClosed = folder.map { closed.contains($0.id) } == true
            let zone = folder?.id ?? "", level = folder == nil ? 0 : 1
            var section: [(Look, Ref)] = []
            if let folder, let title = group.title {
                section.append((Look(id: "group:" + folder.id, kind: .group, height: Theme.paneGap + Theme.treeRow + 2, title: title,
                                     detail: "\(group.rows.count)", chevron: !isClosed, selected: selection == folder.id,
                                     tip: isClosed ? "Show this group’s hosts" : "Hide this group’s hosts",
                                     label: "\(title), group, \(group.rows.count) hosts", value: isClosed ? "Collapsed" : "Expanded"),
                                .group(folder)))
            }
            if !isClosed {
                var block: [(Look, Ref)] = []
                for host in group.rows {
                    let entry = byHost[host.id], sessions = entry?.sessions ?? []
                    let hostClosed = closed.contains(host.id)
                    let mark = hostClosed ? sessions.first { $0.id == selection }?.id ?? host.id : host.id
                    let detail = hostClosed && !sessions.isEmpty ? "\(sessions.count)" : host.detail
                    let live = entry?.live
                    block.append((Look(id: "host:" + host.id, kind: .host, level: level, height: Theme.treeRow + 2, title: host.name,
                                       detail: detail, symbol: host.id == Workspace.thisMac ? "laptopcomputer" : "server.rack",
                                       strong: live == true, chevron: sessions.isEmpty ? nil : !hostClosed, dot: live,
                                       selected: selection == mark, label: "\(host.name), \(detail)",
                                       value: live == true ? "Connected" : live == false ? "Session ended" : nil),
                                  .host(host, sessions, live: live)))
                    let placed = arrange(entry?.rows ?? [], host)
                    guard !hostClosed, !sessions.isEmpty || !placed.projects.isEmpty else { continue }
                    var inner: [(Look, Ref)] = []
                    for (project, rows) in placed.projects {
                        let folded = closed.contains(HomeView.rowID(project)), empty = rows.isEmpty
                        let branch = project.branch.map { ", branch \($0)" } ?? ""
                        inner.append((Look(id: "project:" + project.id, kind: .project, level: level + 1, height: Theme.sessionRow + 2,
                                           title: project.name, detail: project.branch ?? "",
                                           symbol: project.isRepository ? "shippingbox" : "folder", chevron: empty ? nil : !folded,
                                           lines: project.changed > 0 ? [project.added, project.removed, project.changed] : [],
                                           tip: "\(project.root)\(project.branch.map { " on \($0)" } ?? "")\(project.changed > 0 ? ", \(project.changed) files changed" : "")",
                                           label: "\(project.name), project\(branch), \(project.changed) files changed",
                                           value: empty ? "No tabs" : folded ? "Collapsed" : "Expanded"),
                                      .project(project, empty: empty)))
                        if !folded, !empty {
                            var leaves = rows.map { session($0, level: level + 2) }
                            Self.guide(&leaves, level + 1)
                            inner += leaves
                        }
                    }
                    inner += placed.loose.map { session($0, level: level + 1) }
                    for live in placed.live {
                        let note = live.session.clients > 0 ? "Open on another device" : "Left running on the host"
                        let age = live.session.created > 0
                            ? Date(timeIntervalSince1970: TimeInterval(live.session.created)).formatted(.relative(presentation: .numeric, unitsStyle: .narrow))
                            : "" // GNU screen does not say when
                        inner.append((Look(id: live.id, kind: .live, level: level + 1, height: Theme.sessionRow + 2, title: live.title,
                                           detail: age, selected: selection == live.id, tip: "\(note). Click to open it here too.",
                                           label: "\(live.title), \(note.lowercased())"), .live(live)))
                    }
                    Self.guide(&inner, level)
                    block += inner
                }
                if folder != nil, group.rows.isEmpty {
                    block.append((Look(id: "empty:" + zone, kind: .placeholder, height: Theme.sessionRow, title: "Drag a host here",
                                       label: "Drag a host here"), .none))
                }
                if folder != nil { Self.guide(&block, 0) }
                section += block
            }
            for (look, ref) in section {
                var look = look
                look.zone = zone
                add(look, ref)
            }
        }
        let shown = groups.contains { group in !group.rows.isEmpty && group.folder.map { closed.contains($0.id) } != true }
        if !shown, !query.isEmpty {
            add(Look(id: "nothing", kind: .nothing, height: Theme.rowHeight, title: "Nothing matches “\(query)”", label: "Nothing matches “\(query)”"))
        }
        return (looks, refs)
    }

    private func session(_ item: SessionRowItem, level: Int) -> (Look, Ref) {
        let shown = HomeView.shown(of: item, selection: selection)
        let ended = item.sessions.allSatisfy(\.ended), ids = item.sessions.map(\.id)
        let title = item.tab?.name ?? workspace.label(of: shown)
        let agent = workspace.agent(in: ids), count = item.sessions.count
        return (Look(id: item.id, kind: .session, level: level, height: Theme.sessionRow + 2, title: title, symbol: shown.symbol,
                     strong: !ended, count: count, agent: ended ? nil : agent, program: workspace.program(in: ids),
                     selected: selection == shown.id, tip: ended ? "\(title) — ended" : title,
                     label: "\(title), \(count == 1 ? "session" : "\(count) sessions")\(ended ? ", ended" : agent.map { ", agent \($0.rawValue)" } ?? "")"),
                .session(item, shown: shown))
    }

    /// A guide down the rows of an open folder at `level`, 2 points in from its ends.
    private static func guide(_ rows: inout [(Look, Ref)], _ level: Int) {
        for index in rows.indices {
            rows[index].0.guides.append(Guide(x: HomeLayout.inset(level) + Theme.treeSlot / 2, first: index == 0, last: index == rows.count - 1))
        }
    }

    /// A need's row: its height, where its text starts and where its mark's middle is, down from its top. The mark is
    /// on the title's first baseline (`.firstTextBaseline`), as a symbol is: its middle a third of its size above it.
    @MainActor static func needMetrics(_ look: Look) -> (height: CGFloat, text: CGFloat, mark: CGFloat) {
        let titleHeight = TextLayout(look.title, font: Fonts.medium).size.height
        // What it said: 2 under the title's line and a point more (measured against SwiftUI's: 1 pt), its lines each the
        // caption's own height, unrounded (SwiftUI's), the whole up to a pixel.
        let lines = look.said.isEmpty ? 0 : (TextLayout(look.said, font: Fonts.caption, width: needText, maxLines: 2).size.height / 11).rounded()
        let said = look.said.isEmpty ? 0 : 3 + ceil(lines * (Fonts.caption.ascender - Fonts.caption.descender) * 2) / 2
        let glyph: CGFloat = look.agent == .waiting ? 10 : 7.2
        let middle = ceil(Fonts.medium.ascender) - 0.35 * glyph, side = AgentMark.side(10)
        let shift = max(0, side / 2 - middle)
        let content = max(shift + titleHeight + said, shift + middle + side / 2)
        return (12 + content, 6 + shift, 6 + shift + middle - 0.5) // the mark half a point up, as measured
    }

    @MainActor enum Fonts {
        static let body = NSFont.systemFont(ofSize: 11), medium = NSFont.systemFont(ofSize: 11, weight: .medium)
        static let chrome = NSFont.systemFont(ofSize: 10), chromeStrong = NSFont.systemFont(ofSize: 10, weight: .semibold)
        static let caption = NSFont.systemFont(ofSize: 9)
        static let digits = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        static let captionDigits = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
    }
}

extension SidebarCanvas {
    @MainActor final class Coordinator {
        /// The one made last: what the smoke check drives.
        static weak var last: Coordinator?
        var parent: SidebarCanvas
        weak var view: CanvasView?
        weak var list: ListElement?
        var looks: [Look] = []
        var refs: [Ref] = []
        var outlined: String?
        /// Each section's rows, by its drop zone.
        var zones: [String: Range<Int>] = [:]
        /// The session whose name is being typed over its row.
        var editing: String?
        private var texts: [String: TextLayout] = [:]
        private var symbolSizes: [String: CGSize] = [:]

        /// What each row is doing: there, coming (growing from nothing) or going (shrinking to nothing), as `growth` goes.
        enum Phase { case steady, coming, going }
        var phases: [Phase] = []
        /// From 0 to 1 while rows come and go: the rows below glide as SwiftUI's stack made them.
        let growth = SoltzCanvas.Spring<CGFloat>(1, response: nil)
        /// The selection's pill, in the content's coordinates: one for the list, so it glides from row to row.
        let pill = SoltzCanvas.Spring<CGRect>(.zero, response: nil)
        private var pillShown = false, pillRow: String?
        /// How much of a row coming or going is drawn now: each colour of it is this strong.
        private var fade: Float = 1

        init(_ parent: SidebarCanvas) {
            self.parent = parent
            growth.onChange = { [weak self] _ in self?.grew() }
            pill.onChange = { [weak self] _ in self?.view?.setNeedsFrame() }
        }

        /// `Theme.motion`'s spring, or none (Reduce Motion, test runs): then everything is where it goes at once.
        private static var response: Double? { Theme.motion == nil ? nil : 0.3 }

        /// The rows as they are now. Rows that come or go grow or shrink with `growth`; any other change is at once.
        func update(_ new: [Look], _ newRefs: [Ref], outlined: String?) {
            guard let list else { return }
            let current = looks.indices.filter { phases[$0] != .going }.map { looks[$0] }
            guard new != current || outlined != self.outlined else {
                if !growth.isMoving { refs = newRefs } // the objects as they are now
                return
            }
            self.outlined = outlined
            let oldIDs = current.map(\.id), newIDs = new.map(\.id)
            growth.response = Self.response
            if growth.response != nil, view?.window != nil, !current.isEmpty, Set(oldIDs) != Set(newIDs) {
                // The union, in order: each row going after the row it followed.
                let kept = Set(newIDs), at = Dictionary(oldIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
                var merged: [(Look, Ref, Phase)] = [], next = 0
                func flush(to end: Int) {
                    while next < end {
                        if !kept.contains(oldIDs[next]) {
                            var gone = current[next]
                            (gone.label, gone.tip, gone.selected) = (nil, nil, false)
                            merged.append((gone, .none, .going))
                        }
                        next += 1
                    }
                }
                for (index, look) in new.enumerated() {
                    if let old = at[look.id] {
                        flush(to: old)
                        next = max(next, old + 1)
                    }
                    merged.append((look, newRefs[index], at[look.id] == nil ? .coming : .steady))
                }
                flush(to: oldIDs.count)
                (looks, refs, phases) = (merged.map(\.0), merged.map(\.1), merged.map(\.2))
                growth.jump(to: 0)
                growth.move(to: 1, in: view)
            } else if growth.isMoving, oldIDs == newIDs {
                // The same rows while some come or go: each takes its new look in place.
                var next = 0
                for index in looks.indices where phases[index] != .going {
                    (looks[index], refs[index]) = (new[next], newRefs[next])
                    next += 1
                }
            } else {
                (looks, refs, phases) = (new, newRefs, Array(repeating: .steady, count: new.count))
                if growth.isMoving { growth.jump(to: 1) }
            }
            rezone()
            forget()
            list.rowCount = looks.count
            list.invalidateHeights()
            retargetPill()
            view?.setNeedsFrame()
        }

        /// A step of the rows coming and going; at its end those gone leave the list.
        private func grew() {
            guard let list else { return }
            if !growth.isMoving, growth.value >= 1, phases.contains(where: { $0 != .steady }) {
                let keep = looks.indices.filter { phases[$0] != .going }
                (looks, refs, phases) = (keep.map { looks[$0] }, keep.map { refs[$0] }, Array(repeating: .steady, count: keep.count))
                rezone()
                list.rowCount = looks.count
            }
            list.invalidateHeights()
            retargetPill()
            view?.setNeedsFrame()
        }

        func height(_ index: Int) -> CGFloat {
            guard looks.indices.contains(index), phases.indices.contains(index) else { return Theme.sessionRow }
            let full = looks[index].height
            switch phases[index] {
            case .steady: return full
            case .coming: return full * min(max(growth.value, 0), 1)
            case .going: return full * (1 - min(max(growth.value, 0), 1))
            }
        }

        private func rezone() {
            zones = [:]
            for (index, look) in looks.enumerated() {
                guard let zone = look.zone else { continue }
                zones[zone] = (zones[zone]?.lowerBound ?? index)..<(index + 1)
            }
        }

        /// The pill goes to the selected row's highlight: gliding when the selection moved to another row, with its
        /// row when the rows moved under it.
        private func retargetPill() {
            pill.response = Self.response
            guard let list, let index = looks.indices.first(where: { looks[$0].selected }),
                  let rect = highlight(looks[index], list.rect(ofRow: index)) else {
                (pillShown, pillRow) = (false, nil)
                return
            }
            let target = rect.offsetBy(dx: 0, dy: list.offset - list.frame.minY), id = looks[index].id
            if !pillShown || view?.window == nil || (id == pillRow && !pill.isMoving) {
                if !pillShown || target != pill.value { pill.jump(to: target) }
            } else if target != pill.target {
                pill.move(to: target, in: view)
            }
            (pillShown, pillRow) = (true, id)
        }

        /// The pixels a point has here: a Text in a row is as wide as its line rounded up to a pixel, as SwiftUI places it.
        private var scale: CGFloat { view?.window?.backingScaleFactor ?? 2 }

        private func tone(_ p: PaintContext, _ color: NSColor) -> CanvasColor { p.color(color).opacity(fade) }

        /// A grey of the labels' as SwiftUI drew it on the glass (`CanvasInk`, measured against the old rows).
        private func ink(_ p: PaintContext, _ color: NSColor, _ style: CanvasInk.Style) -> CanvasColor {
            p.color(color).opacity(fade * CanvasInk.swiftUI(style, p))
        }

        var workspace: Workspace { parent.workspace }

        func look(_ index: Int) -> Look? { looks.indices.contains(index) ? looks[index] : nil }

        func session(_ id: String) -> Int? {
            refs.firstIndex { if case .session(_, let shown) = $0 { shown.id == id } else { false } }
        }

        // MARK: Clicks

        /// One click, a second told by the event's count, as the SwiftUI rows did.
        func click(_ index: Int, _ event: NSEvent) {
            guard refs.indices.contains(index) else { return }
            switch refs[index] {
            case .group(let folder): parent.toggle(folder.id)
            case let .host(row, sessions, live):
                let second = event.clickCount == 2
                // A host with sessions shows its tab (the pill goes to the session shown); one without is only selected.
                if live != nil {
                    workspace.show(row.id)
                    parent.selection = workspace.activeSession?.id
                } else {
                    parent.selection = row.id
                    if !second { parent.focusSearch() }
                }
                // It opens or closes its folder too; the second click of two gives it back, and connects a host with no tab.
                if !sessions.isEmpty { parent.toggle(row.id) }
                if second { workspace.open(row.id) }
            case .session(_, let shown):
                if event.clickCount == 2 { return workspace.renaming = shown.id }
                parent.selection = shown.id
                workspace.reveal(shown.id)
            case let .project(project, empty):
                if empty { workspace.openTerminal(in: project) } else { parent.toggle(HomeView.rowID(project)) }
            case .live(let row): workspace.join(row)
            case .need(let session): workspace.reveal(session.id)
            case .none: break
            }
        }

        /// VoiceOver's press: the row's action, as the SwiftUI rows' `accessibilityAction` was, not its tap.
        func press(_ index: Int) {
            guard refs.indices.contains(index) else { return }
            switch refs[index] {
            case .host(let row, _, _): workspace.open(row.id)
            case .session(_, let shown): workspace.reveal(shown.id)
            case .group(let folder): parent.toggle(folder.id)
            case let .project(project, empty):
                if empty { workspace.openTerminal(in: project) } else { parent.toggle(HomeView.rowID(project)) }
            case .live(let row): workspace.join(row)
            case .need(let session): workspace.reveal(session.id)
            case .none: break
            }
        }

        func actions(_ index: Int) -> [(name: String, run: @MainActor () -> Void)] {
            guard refs.indices.contains(index) else { return [] }
            switch refs[index] {
            case let .host(row, sessions, _) where !sessions.isEmpty:
                return [(looks[index].chevron == false ? "Open" : "Close", { [weak self] in self?.parent.toggle(row.id) })]
            case let .session(item, shown):
                return [("Rename", { [weak self] in self?.workspace.renaming = shown.id }),
                        ("Close", { [weak self] in item.sessions.forEach { self?.workspace.close($0.id) } })]
            case .live(let row):
                return [("End Session", { [weak self] in self?.workspace.endLive(row) })]
            default: return []
            }
        }

        // MARK: Parts in a row

        /// The rectangle the row's highlight fills, and its corners.
        static let radius = Theme.rowPill / 2 - 4

        private func box(_ rect: CGRect) -> CGRect { rect.insetBy(dx: Theme.rowInset, dy: 0) }

        /// The middle of a row's content: a group's under its gap.
        private func middle(_ look: Look, _ rect: CGRect) -> CGFloat {
            switch look.kind {
            case .group: rect.minY + Theme.paneGap + 1 + Theme.treeRow / 2
            case .host: rect.minY + 1 + Theme.treeRow / 2
            default: rect.midY
            }
        }

        private func highlight(_ look: Look, _ rect: CGRect) -> CGRect? {
            let box = box(rect)
            switch look.kind {
            case .group: return CGRect(x: box.minX, y: rect.minY + Theme.paneGap + 1, width: box.width, height: Theme.treeRow)
            case .host, .project, .session, .live:
                let start = box.minX + HomeLayout.pillStart(look.level), height = look.kind == .host ? Theme.treeRow : Theme.sessionRow
                return CGRect(x: start, y: rect.minY + 1, width: box.maxX - start, height: height)
            case .need: return box
            default: return nil
            }
        }

        /// A host's row: its name, the dot after it and the detail at its right, in the room they share; the name first.
        private func hostParts(_ look: Look, _ rect: CGRect, hovered: Bool) -> (name: TextLayout, nameX: CGFloat, dot: CGRect?, detail: TextLayout?, end: CGFloat) {
            let box = box(rect), mid = middle(look, rect), left = box.minX + HomeLayout.inset(look.level)
            let nameX = left + Theme.treeSlot + 4 + Theme.treeIcon + 4, end = box.maxX - 4
            let room = end - nameX, dotWidth: CGFloat = look.dot == nil ? 0 : 10, spacer: CGFloat = 4 + 8 + 4
            let pad = Theme.cardInset - Theme.rowInset - 4
            let detailIdeal = hovered ? 0 : laid(look.detail, Fonts.digits, .secondaryLabelColor, nil).advance(scale: scale) + pad
            let nameWidth = min(laid(look.title, Fonts.medium, .labelColor, nil).advance(scale: scale),
                                room - dotWidth - spacer - (hovered ? Theme.paneButton : min(detailIdeal, 10 + pad)))
            let name = laid(look.title, Fonts.medium, .labelColor, max(nameWidth, 1))
            let dot = look.dot == nil ? nil : CGRect(x: nameX + name.advance(scale: scale) + 4, y: mid - 3, width: 6, height: 6)
            let detail = hovered ? nil : laid(look.detail, Fonts.digits, .secondaryLabelColor,
                                               max(min(detailIdeal, room - name.advance(scale: scale) - dotWidth - spacer) - pad, 1))
            return (name, nameX, dot, detail, end)
        }

        /// A project's row: its name, branch and count share the room as an HStack shares it, the smallest first.
        private func projectParts(_ look: Look, _ rect: CGRect) -> (name: TextLayout, branch: TextLayout?, count: [(TextLayout, CGFloat)], countWidth: CGFloat) {
            let box = box(rect), left = box.minX + HomeLayout.inset(look.level)
            let nameX = left + Theme.treeSlot + 4 + Theme.treeIcon + 4, end = box.maxX - 4
            var count: [(TextLayout, CGFloat)] = [], x: CGFloat = 0
            if look.lines.count == 3 {
                let (added, removed, files) = (look.lines[0], look.lines[1], look.lines[2])
                let parts: [(String, GitChange)] = added + removed > 0
                    ? (added > 0 ? [("+" + LineCount.short(added), .added)] : []) + (removed > 0 ? [("−" + LineCount.short(removed), .deleted)] : [])
                    : [("±\(files)", .modified)]
                for (text, change) in parts {
                    let laid = laid(text, Fonts.captionDigits, Self.gitColors[change] ?? .labelColor, nil, colorKey: "\(change)")
                    count.append((laid, x))
                    x += laid.advance(scale: scale) + 3
                }
                x -= 3
            }
            let ideals = [laid(look.title, Fonts.body, .labelColor, nil).advance(scale: scale)] + (look.detail.isEmpty ? [] : [laid(look.detail, Fonts.caption, .secondaryLabelColor, nil).advance(scale: scale)])
            let gaps = CGFloat(ideals.count - 1 + (count.isEmpty ? 0 : 1)) * 4
            let widths = Self.share(ideals, end - nameX - (4 + 4) - gaps - x)
            let name = laid(look.title, Fonts.body, .labelColor, max(widths[0], 1))
            let branch = widths.count > 1 ? laid(look.detail, Fonts.caption, .secondaryLabelColor, max(widths[1], 1), truncation: .middle) : nil
            return (name, branch, count, x)
        }

        /// Git's colours made once: an `NSColor` made per row per frame missed the resolved-colour cache.
        private static let gitColors = Dictionary(uniqueKeysWithValues: [GitChange.added, .deleted, .modified, .conflict].map { ($0, NSColor($0.color)) })

        /// As an HStack shares a width among children of one priority: the smallest first, each its ideal or its share.
        static func share(_ ideals: [CGFloat], _ room: CGFloat) -> [CGFloat] {
            var widths = ideals, left = max(room, 0), rest = CGFloat(ideals.count)
            for index in ideals.indices.sorted(by: { ideals[$0] < ideals[$1] }) {
                widths[index] = min(ideals[index], left / rest)
                left -= widths[index]
                rest -= 1
            }
            return widths
        }

        // MARK: Regions: the chevron, the "+", Close, and the parts with tips of their own

        /// Whether the region with the keys is one of those shown only under the pointer.
        static func showsButtons(_ focused: String?) -> Bool { focused == "new" || focused == "close" }

        func regions(_ index: Int, _ rect: CGRect) -> [RowRegion] {
            guard let look = look(index), refs.indices.contains(index) else { return [] }
            let box = box(rect), mid = middle(look, rect)
            let button = CGRect(x: box.maxX - 4 - Theme.paneButton, y: mid - Theme.paneButton / 2, width: Theme.paneButton, height: Theme.paneButton)
            // "+" and Close are there only while the row is under the pointer (`whileHovered`), as drawn; the count only while not.
            let hovered = list?.hovered == index || Self.showsButtons(list?.focusedRegion(key: index))
            switch refs[index] {
            case let .host(row, sessions, live):
                var regions: [RowRegion] = []
                // The chevron lies over the row: a click on it is the folder's alone.
                if !sessions.isEmpty {
                    let left = box.minX + HomeLayout.inset(look.level)
                    regions.append(RowRegion(id: "chevron", rect: CGRect(x: left, y: mid - Theme.treeSlot / 2, width: Theme.treeSlot, height: Theme.treeSlot),
                                             press: { [weak self] _ in self?.parent.toggle(row.id) }, keyFocus: true))
                }
                if let live, let dot = hostParts(look, rect, hovered: hovered).dot {
                    regions.append(RowRegion(id: "dot", rect: dot.insetBy(dx: -3, dy: -3), toolTip: live ? "Connected" : "Session ended"))
                }
                regions.append(RowRegion(id: "new", rect: button, toolTip: "New tab on \(row.name): a terminal, an agent, an editor, files or a page",
                                         press: { [weak self] _ in self?.popUp(index, below: button) }, pressesOnMouseDown: true, whileHovered: true,
                                         keyFocus: true, focusRadius: Theme.paneButton / 2))
                return regions
            case .project(let project, _):
                var regions: [RowRegion] = []
                if look.lines.count == 3, !hovered {
                    let parts = projectParts(look, rect)
                    let (added, removed, files) = (look.lines[0], look.lines[1], look.lines[2])
                    regions.append(RowRegion(id: "count", rect: CGRect(x: box.maxX - 4 - parts.countWidth, y: rect.minY, width: parts.countWidth, height: rect.height),
                                             toolTip: added + removed > 0 ? "\(added) lines added and \(removed) removed since the last commit, in \(files) changed files"
                                                 : "\(files) files changed since the last commit"))
                }
                regions.append(RowRegion(id: "new", rect: button, toolTip: "New tab in \(project.name): a terminal, an agent, an editor or files",
                                         press: { [weak self] _ in self?.popUp(index, below: button) }, pressesOnMouseDown: true, whileHovered: true,
                                         keyFocus: true, focusRadius: Theme.paneButton / 2))
                return regions
            case let .session(item, shown):
                guard editing != shown.id else { return [] }
                let count = item.sessions.count
                return [RowRegion(id: "close", rect: button, toolTip: count == 1 ? "Close this session" : "Close these \(count) sessions",
                                  press: { [weak self] _ in item.sessions.forEach { self?.workspace.close($0.id) } }, whileHovered: true,
                                  keyFocus: true, focusRadius: Theme.paneButton / 2)]
            case .need:
                let side = AgentMark.side(10)
                let center = CGPoint(x: box.minX + Theme.cardInset - Theme.rowInset + Theme.treeIcon / 2, y: rect.minY + look.markY)
                return [RowRegion(id: "mark", rect: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side),
                                  toolTip: "\(look.program ?? "Agent"): \((look.agent ?? .waiting).rawValue)")]
            default: return []
            }
        }

        // MARK: Painting

        /// What a row was last drawn as: a change of it is cross-faded, as SwiftUI animated the rows' hover and state.
        struct Shown: Equatable {
            var look: Look
            var hovered: Bool
            var region: String?
            var pressed: String?
            var focused: String?
        }

        private var painted: [String: Shown] = [:]
        private var fades: [String: (old: Shown, spring: SoltzCanvas.Spring<CGFloat>)] = [:]
        /// A cross-fade draws a row in passes: the parts of the old and the new are collected, then those only in the old
        /// fade out, those only in the new fade in, and those in both are drawn once, whole.
        private enum Pass { case plain, collect, old, new }
        private var pass = Pass.plain, collected: Set<String> = [], other: Set<String> = []
        private var rowFade: Float = 1, progress: Float = 1

        /// Whether the part named `key` is drawn in this pass; `fade` is its strength then.
        private func part(_ key: String) -> Bool {
            switch pass {
            case .plain: fade = rowFade
            case .collect: collected.insert(key); return false
            case .old: fade = rowFade * (1 - progress); return !other.contains(key)
            case .new: fade = rowFade * (other.contains(key) ? 1 : progress)
            }
            return true
        }

        func paint(_ index: Int, _ row: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ p: PaintContext) {
            guard let look = look(index) else { return }
            let phase = phases.indices.contains(index) ? phases[index] : .steady
            let grown = Float(min(max(growth.value, 0), 1))
            rowFade = phase == .coming ? grown : phase == .going ? 1 - grown : 1
            let now = Shown(look: look, hovered: state.hovered, region: state.hoveredRegion, pressed: state.pressedRegion, focused: state.focusedRegion)
            if phase == .steady, let before = painted[look.id], before != now, let response = Self.response, let view, view.window != nil,
               !(scrolled && before.look == now.look) {
                let spring = SoltzCanvas.Spring<CGFloat>(0, response: response), id = look.id
                spring.onChange = { [weak self, weak spring] _ in
                    guard let self else { return }
                    if spring?.isMoving != true { fades[id] = nil }
                    self.view?.setNeedsFrame()
                }
                fades[id] = (before, spring)
                spring.move(to: 1, in: view)
            }
            // One bounce as it starts to ask, and as it stops: a mark that changed is seen to.
            if let before = painted[look.id], (before.look.agent == .asking) != (look.agent == .asking), Self.response != nil {
                startBounce(look.id)
            }
            if phase == .steady { painted[look.id] = now }
            // A row coming or going is drawn at its full height from its top, cut to the room it has so far.
            let rect = CGRect(x: row.minX, y: row.minY, width: row.width, height: look.height)
            scene.pushClip(row)
            if phase == .steady, let fading = fades[look.id] {
                progress = Float(min(max(fading.spring.value, 0), 1))
                var old = state
                (old.hovered, old.hoveredRegion, old.pressedRegion, old.focusedRegion) = (fading.old.hovered, fading.old.region, fading.old.pressed, fading.old.focused)
                pass = .collect
                collected = []
                paint(fading.old.look, index, rect, old, &scene, p)
                let oldParts = collected
                collected = []
                paint(look, index, rect, state, &scene, p)
                (pass, other) = (.old, collected)
                paint(fading.old.look, index, rect, old, &scene, p)
                (pass, other) = (.new, oldParts)
                paint(look, index, rect, state, &scene, p)
            } else {
                pass = .plain
                paint(look, index, rect, state, &scene, p)
            }
            (pass, fade, rowFade) = (.plain, 1, 1)
            scene.popClip()
        }

        /// Hover that changes because the list moved under the pointer is drawn at once, not faded: a fourth of the paint
        /// for the rows crossing the pointer, and no frames once the fingers stop (measured: 199–229 ms of CPU against 237–273).
        /// The list scrolls, or stopped a moment ago: with `overscan` hover is found again 0.12 s after a scroll ends.
        private var scrolled: Bool { CACurrentMediaTime() - lastScroll < 0.25 }
        private var lastScroll: CFTimeInterval = 0, toldOffset: CGFloat = 0

        /// The list's offset changed: the name being typed stays over its row, as SwiftUI's field scrolled with it.
        func scrolled(to offset: CGFloat) {
            let delta = offset - toldOffset
            (toldOffset, lastScroll) = (offset, CACurrentMediaTime())
            guard editing != nil, let field = view?.subviews.first(where: { $0 is NSTextField }) else { return }
            field.frame.origin.y -= delta
        }

        /// When each mark's bounce began: AgentMark's keyframes, 1 → 1.3 in 0.12 s and back in 0.22.
        private var bounces: [String: CFTimeInterval] = [:]

        private func startBounce(_ id: String) {
            guard let view, view.window != nil else { return }
            let start = CACurrentMediaTime()
            bounces[id] = start
            view.animate { [weak self] now in
                guard let self, bounces[id] == start else { return false }
                if now - start >= 0.34 { bounces[id] = nil }
                self.view?.setNeedsFrame()
                return bounces[id] != nil
            }
        }

        /// A mark's size now, against its own: in steps of a fiftieth, so the glyphs drawn for it are few.
        private func bounce(of id: String) -> CGFloat {
            guard let start = bounces[id] else { return 1 }
            let t = CACurrentMediaTime() - start
            func ease(_ x: Double) -> Double { let x = min(max(x, 0), 1); return x * x * (3 - 2 * x) }
            let scale = 1 + 0.3 * (t < 0.12 ? ease(t / 0.12) : 1 - ease((t - 0.12) / 0.22))
            return (scale * 50).rounded() / 50
        }

        /// Rows scrolled out of view are forgotten: one scrolled back is drawn as it is, not faded from what it was.
        func shown(_ rows: Range<Int>) {
            let ids = Set(rows.compactMap { look($0)?.id })
            painted = painted.filter { ids.contains($0.key) }
            fades = fades.filter { ids.contains($0.key) }
        }

        /// What is past its rows is forgotten: a row painted again later is not faded from what it was.
        private func forget() {
            let ids = Set(looks.map(\.id))
            painted = painted.filter { ids.contains($0.key) }
            fades = fades.filter { ids.contains($0.key) }
        }

        private func paint(_ look: Look, _ index: Int, _ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ p: PaintContext) {
            let box = box(rect), mid = middle(look, rect), whole = pass == .plain || pass == .new
            if part("guides") {
                for guide in look.guides { // behind the rows of the folder, as the SwiftUI guide was behind its stack
                    let top = rect.minY + (guide.first ? 2 : 0), bottom = rect.maxY - (guide.last ? 2 : 0)
                    scene.shape(CGRect(x: box.minX + guide.x, y: top, width: 1, height: bottom - top), fill: tone(p, .separatorColor))
                }
            }
            let hovered = state.hovered && look.kind != .needsHeader && look.kind != .needsRule && look.kind != .placeholder && look.kind != .nothing
            // A row's "+" and Close show while one of its buttons has the keys (Full Keyboard Access), as under the pointer.
            let buttons = hovered || Self.showsButtons(state.focusedRegion)
            // The selection's pill, this row's part of it: lighter than the card in both appearances.
            if whole, pillShown, let list {
                let pill = pill.value.offsetBy(dx: 0, dy: list.frame.minY - list.offset)
                if pill.intersects(rect) { scene.shape(pill, radius: Self.radius, fill: p.color(.controlColor)) }
            }
            if hovered, !look.selected, let fill = highlight(look, rect), part("fill") {
                scene.shape(fill, radius: look.kind == .need ? fill.height / 2 : Self.radius, fill: tone(p, .quaternarySystemFill))
            }
            switch look.kind {
            case .needsHeader:
                if part("title") { put(laid(look.title, Fonts.chromeStrong, .secondaryLabelColor, nil), x: box.minX + 12, mid: mid, .secondary, font: Fonts.chromeStrong, &scene, p) }
            case .needsRule:
                if part("rule") { scene.shape(CGRect(x: box.minX + 12, y: rect.minY + 6, width: box.width - 24, height: 1), fill: tone(p, .separatorColor)) }
            case .placeholder:
                if part("title") {
                    put(laid(look.title, Fonts.caption, .tertiaryLabelColor, nil), x: box.minX + HomeLayout.inset(1) + Theme.treeSlot, mid: mid, .tertiary, font: Fonts.caption, &scene, p)
                }
            case .nothing:
                if part("title:" + look.title) { put(laid(look.title, Fonts.body, .secondaryLabelColor, box.width - 24), x: box.minX + 12, mid: mid, .secondary, font: Fonts.body, &scene, p) }
            case .group:
                let left = box.minX + HomeLayout.inset(0)
                if part("chevron:\(look.chevron == true)") { chevron(look.chevron, at: CGPoint(x: left + Theme.treeSlot / 2, y: mid), &scene, p) }
                if part("icon:\(look.chevron == false)") {
                    scene.symbol(look.chevron == false ? "folder.fill" : "folder", center: CGPoint(x: left + Theme.treeSlot + 4 + Theme.treeIcon / 2, y: mid),
                                 size: 13, color: ink(p, .secondaryLabelColor, .secondary), cache: p.cache, scale: p.scale)
                }
                let count = laid(look.detail, Fonts.digits, .tertiaryLabelColor, nil)
                let countX = box.maxX - (Theme.cardInset - Theme.rowInset) - count.advance(scale: scale)
                if part("count:" + look.detail) { put(count, x: countX, mid: mid, .tertiary, font: Fonts.digits, &scene, p) }
                let titleX = left + Theme.treeSlot + 4 + Theme.treeIcon + 4
                if part("title:" + look.title) {
                    put(laid(look.title, Fonts.medium, .secondaryLabelColor, max(countX - (4 + 8 + 4) - titleX, 1)), x: titleX, mid: mid, .secondary, font: Fonts.medium, &scene, p)
                }
            case .host:
                let left = box.minX + HomeLayout.inset(look.level)
                if let open = look.chevron, part("chevron:\(open)") { chevron(open, at: CGPoint(x: left + Theme.treeSlot / 2, y: mid), &scene, p) }
                if part("icon:\(look.symbol):\(look.strong)") {
                    scene.symbol(look.symbol, center: CGPoint(x: left + Theme.treeSlot + 4 + Theme.treeIcon / 2, y: mid), size: 13,
                                 color: look.strong ? ink(p, .labelColor, .primarySymbol) : ink(p, .secondaryLabelColor, .secondary), cache: p.cache, scale: p.scale)
                }
                let parts = hostParts(look, rect, hovered: buttons)
                if part("name:" + look.title) { put(parts.name, x: parts.nameX, mid: mid, .primary, font: Fonts.medium, &scene, p) }
                // The dot arrives, greys and leaves with its session.
                if let dot = parts.dot, let live = look.dot, part("dot:\(live)") {
                    scene.shape(dot, radius: 3, fill: live ? CanvasInk.onGlass(.systemGreen, p).opacity(fade) : ink(p, .tertiaryLabelColor, .tertiary))
                }
                if let detail = parts.detail {
                    if part("detail:" + look.detail) {
                        put(detail, x: parts.end - (Theme.cardInset - Theme.rowInset - 4) - detail.advance(scale: scale), mid: mid, .secondary, font: Fonts.digits, &scene, p)
                    }
                } else if part("plus") {
                    plus(at: CGPoint(x: parts.end - Theme.paneButton / 2, y: mid), state, &scene, p)
                }
            case .project:
                let left = box.minX + HomeLayout.inset(look.level), end = box.maxX - 4
                if let open = look.chevron, part("chevron:\(open)") { chevron(open, at: CGPoint(x: left + Theme.treeSlot / 2, y: mid), &scene, p) }
                if part("icon:" + look.symbol) {
                    scene.symbol(look.symbol, center: CGPoint(x: left + Theme.treeSlot + 4 + Theme.treeIcon / 2, y: mid), size: 10,
                                 color: ink(p, .secondaryLabelColor, .secondary), cache: p.cache, scale: p.scale)
                }
                let nameX = left + Theme.treeSlot + 4 + Theme.treeIcon + 4
                if buttons {
                    if part("name:" + look.title) {
                        put(laid(look.title, Fonts.body, .labelColor, max(end - Theme.paneButton - (4 + 4 + 4) - nameX, 1)), x: nameX, mid: mid, .primary, font: Fonts.body, &scene, p)
                    }
                    if part("plus") { plus(at: CGPoint(x: end - Theme.paneButton / 2, y: mid), state, &scene, p) }
                } else {
                    let parts = projectParts(look, rect)
                    if part("name:" + look.title) { put(parts.name, x: nameX, mid: mid, .primary, font: Fonts.body, &scene, p) }
                    let countX = end - parts.countWidth
                    if part("count:\(look.lines)") { for (laid, x) in parts.count { put(laid, x: countX + x, mid: mid, .colored, font: Fonts.captionDigits, &scene, p) } }
                    if let branch = parts.branch, part("branch:" + look.detail) {
                        put(branch, x: countX - (parts.count.isEmpty ? 0 : 4) - branch.advance(scale: scale), mid: mid, .secondary, font: Fonts.caption, &scene, p)
                    }
                }
            case .session:
                let left = box.minX + HomeLayout.inset(look.level) + Theme.treeSlot + 4
                if part("icon:\(look.symbol):\(look.count)") { stack(look.symbol, count: look.count, at: CGPoint(x: left + Theme.treeIcon / 2, y: mid), &scene, p) }
                let slot = CGRect(x: box.maxX - 4 - Theme.paneButton, y: mid - Theme.paneButton / 2, width: Theme.paneButton, height: Theme.paneButton)
                let titleX = left + Theme.treeIcon + 4
                guard refs.indices.contains(index), case .session(_, let shown) = refs[index] else { break }
                let renaming = editing == shown.id
                if !renaming, part("title:\(look.title):\(look.strong)") { // the field over it shows the name being typed
                    put(laid(look.title, Fonts.body, look.strong ? .labelColor : .secondaryLabelColor, max(slot.minX - (4 + 4 + 4) - titleX, 1)),
                        x: titleX, mid: mid, look.strong ? .primary : .secondary, font: Fonts.body, &scene, p)
                }
                if buttons, !renaming {
                    let button = ControlState(hovered: state.hoveredRegion == "close", pressed: state.pressedRegion == "close")
                    if part("close:\(button.hovered):\(button.pressed)") { close(in: slot, button, &scene, p) }
                } else if let agent = look.agent, part("mark:\(agent):\(look.program ?? "")") {
                    mark(agent, look.program, at: CGPoint(x: slot.midX, y: slot.midY), scale: bounce(of: look.id), selected: look.selected, &scene, p)
                }
            case .live:
                let left = box.minX + HomeLayout.inset(look.level) + Theme.treeSlot + 4
                if part("icon") {
                    scene.symbol("rectangle.connected.to.line.below", center: CGPoint(x: left + Theme.treeIcon / 2, y: mid), size: 10,
                                 color: ink(p, .secondaryLabelColor, .secondary), cache: p.cache, scale: p.scale)
                }
                var end = box.maxX - 4
                if !look.detail.isEmpty {
                    let age = laid(look.detail, Fonts.digits, .secondaryLabelColor, nil)
                    end -= Theme.cardInset - Theme.rowInset - 4 + age.advance(scale: scale)
                    if part("age:" + look.detail) { put(age, x: end, mid: mid, .secondary, font: Fonts.digits, &scene, p) }
                }
                let titleX = left + Theme.treeIcon + 4
                if part("title:" + look.title) {
                    put(laid(look.title, Fonts.body, .secondaryLabelColor, max(end - (look.detail.isEmpty ? 4 + 4 : 4 + 4 + 4) - titleX, 1)), x: titleX, mid: mid, .secondary, font: Fonts.body, &scene, p)
                }
            case .need:
                let x = box.minX + Theme.cardInset - Theme.rowInset
                if part("mark:\(look.agent ?? .waiting):\(look.program ?? "")") {
                    mark(look.agent ?? .waiting, look.program, at: CGPoint(x: x + Theme.treeIcon / 2, y: rect.minY + look.markY), scale: bounce(of: look.id), &scene, p)
                }
                let textX = x + Theme.treeIcon + 6
                let ideals = [laid(look.title, Fonts.medium, .labelColor, nil).advance(scale: scale), laid(look.detail, Fonts.caption, .secondaryLabelColor, nil).advance(scale: scale)]
                let widths = Self.share(ideals, SidebarCanvas.needText - 6)
                let title = laid(look.title, Fonts.medium, .labelColor, max(widths[0], 1))
                let top = rect.minY + look.textTop
                if part("title:" + look.title) { put(title, x: textX, mid: top + title.size.height / 2, .primary, &scene, p) }
                if part("host:" + look.detail) {
                    put(laid(look.detail, Fonts.caption, .secondaryLabelColor, max(widths[1], 1)), x: textX + title.advance(scale: scale) + 6,
                        mid: top + title.size.height / 2, .secondary, &scene, p)
                }
                if !look.said.isEmpty, part("said:" + look.said) {
                    let said = laid(look.said, Fonts.caption, .secondaryLabelColor, SidebarCanvas.needText, lines: 2)
                    put(said, x: textX, mid: top + title.size.height + 3 + said.size.height / 2, .secondary, &scene, p)
                }
            }
            // Where a host dropped would go: the outline round the whole section, this row's part of it.
            if whole, let zone = look.zone, zone == outlined, let rows = zones[zone], let list {
                let first = list.rect(ofRow: rows.lowerBound), last = list.rect(ofRow: rows.upperBound - 1)
                scene.pushClip(rect)
                scene.shape(CGRect(x: box.minX, y: first.minY, width: box.width, height: last.maxY - first.minY), radius: Self.radius,
                            border: p.color(.controlAccentColor).opacity(rowFade), width: 2)
                scene.popClip()
            }
        }

        /// Session Close: a pane header's button; while it fades, the same drawn at the fade's strength.
        private func close(in slot: CGRect, _ state: ControlState, _ scene: inout SoltzCanvas.Scene, _ p: PaintContext) {
            guard fade < 1 else {
                CanvasControls.paneButton("xmark", in: slot, state: state, &scene, p)
                return
            }
            let scale: CGFloat = state.pressed ? 0.9 : 1, center = CGPoint(x: slot.midX, y: slot.midY)
            if state.hovered {
                let side = slot.height * scale
                scene.shape(CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side), radius: side / 2, fill: tone(p, .tertiarySystemFill))
            }
            scene.symbol("xmark", center: center, size: Theme.paneIcon * scale, color: ink(p, .labelColor, .primarySymbol).opacity(state.hovered ? 1 : 0.6),
                         cache: p.cache, scale: p.scale)
        }

        private enum Ink { case primary, secondary, tertiary, colored }

        /// Text centred on `mid` as an HStack centres it, in the strength AppKit's vibrancy gives it on the glass. Given its
        /// `font`, as SwiftUI places a line: its box the font's own height (ascender to descender, unrounded) centred, the
        /// baseline on a pixel; the canvas's box is that rounded to points, which put 11 point text a pixel low at 2×.
        /// Without, its box centred on a pixel (a line placed by its top, as a need's).
        private func put(_ text: TextLayout, x: CGFloat, mid: CGFloat, _ ink: Ink, font: NSFont? = nil, _ scene: inout SoltzCanvas.Scene,
                         _ p: PaintContext) {
            let top = font.map { font in
                ((mid + (font.ascender + font.descender) / 2) * p.scale).rounded() / p.scale - font.ascender.rounded()
            } ?? ((mid - text.size.height / 2) * p.scale).rounded() / p.scale
            let opacity: Float = switch ink {
            case .primary: CanvasInk.swiftUI(.primary, p)
            case .secondary: CanvasInk.swiftUI(.secondary, p)
            case .tertiary: CanvasInk.swiftUI(.tertiary, p)
            case .colored: CanvasInk.swiftUI(.colored, p)
            }
            scene.text(text, at: CGPoint(x: x, y: top), cache: p.cache, scale: p.scale, appearance: p.appearance, opacity: opacity * fade)
        }

        /// `width` nil: one line as long as it is.
        private func laid(_ text: String, _ font: NSFont, _ color: NSColor, _ width: CGFloat?, truncation: Truncation = .tail,
                          lines: Int = 1, colorKey: String? = nil) -> TextLayout {
            let key = "\(text)\u{0}\(font.fontName)\u{0}\(font.pointSize)\u{0}\(colorKey ?? color.description)\u{0}\(width.map { Int(($0 * 2).rounded()) } ?? -1)\u{0}\(truncation)\u{0}\(lines)"
            if let have = texts[key] { return have }
            if texts.count > 4000 { texts.removeAll(keepingCapacity: true) }
            let made = TextLayout(text, font: font, color: color, width: width, maxLines: lines, truncation: truncation)
            texts[key] = made
            return made
        }

        private func chevron(_ open: Bool?, at center: CGPoint, _ scene: inout SoltzCanvas.Scene, _ p: PaintContext) {
            scene.symbol(open == true ? "chevron.down" : "chevron.right", center: center, size: 9, weight: .semibold,
                         color: ink(p, .secondaryLabelColor, .secondary), cache: p.cache, scale: p.scale)
        }

        /// A row's "+": a `.plain` button's symbol, as the SwiftUI `Menu` drew it (not a pane header's button).
        private func plus(at center: CGPoint, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ p: PaintContext) {
            guard fade < 1 else {
                CanvasControls.icon("plus", size: Theme.paneIcon, weight: .regular, ink: CanvasInk.swiftUI(.secondary, p), in: CanvasControls.paneButtonRect(center: center),
                                           state: ControlState(hovered: state.hoveredRegion == "new", pressed: state.pressedRegion == "new"), &scene, p)
                return
            }
            scene.symbol("plus", center: center, size: Theme.paneIcon, color: ink(p, .secondaryLabelColor, .secondary), cache: p.cache, scale: p.scale)
        }

        /// A session's icon, and over it the top edge of each card under it: a stack of the tab's panes, centred as a whole.
        private func stack(_ symbol: String, count: Int, at center: CGPoint, _ scene: inout SoltzCanvas.Scene, _ p: PaintContext) {
            let under = min(count - 1, Theme.stackMost), shift = CGFloat(under) * Theme.stackRise / 2
            let ink = ink(p, .secondaryLabelColor, .secondary)
            scene.symbol(symbol, center: CGPoint(x: center.x, y: center.y + shift), size: 10, color: ink, cache: p.cache, scale: p.scale)
            guard under > 0 else { return }
            // SwiftUI's vibrancy fills a Capsule fainter than it draws a symbol of the same style (editor.png, editor-light.png).
            let edge = ink.opacity(p.isDark ? 0.49 : 0.4)
            let size = size(ofSymbol: symbol, 10)
            for card in 1...under {
                let inset = CGFloat(card) * Theme.stackRise
                scene.shape(CGRect(x: center.x - size.width / 2 + inset, y: center.y + shift - size.height / 2 - inset,
                                   width: size.width - 2 * inset, height: Theme.stackLine), radius: Theme.stackLine / 2, fill: edge)
            }
        }

        private func size(ofSymbol name: String, _ points: CGFloat) -> CGSize {
            let key = "\(name)\u{0}\(points)"
            if let have = symbolSizes[key] { return have }
            let size = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: points, weight: .regular))?.size ?? .zero
            symbolSizes[key] = size
            return size
        }

        /// `AgentMark`: at work and asking a badge, the glyph white on the tint or orange; waiting, the glyph alone, quiet.
        private func mark(_ agent: TerminalSession.Agent, _ program: String?, at center: CGPoint, scale: CGFloat = 1,
                          selected: Bool = false, _ scene: inout SoltzCanvas.Scene, _ p: PaintContext) {
            let badge = agent != .waiting, side = AgentMark.side(10) * scale, glyph: CGFloat = (badge ? 7.2 : 10) * scale
            if badge {
                scene.shape(CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side), radius: side / 2,
                            fill: agent == .asking ? CanvasInk.askingOrange(dark: p.isDark, selected: selected).opacity(fade) : tone(p, .controlAccentColor))
            }
            let ink = badge ? CanvasColor(r: 1, g: 1, b: 1).opacity(fade) : ink(p, .secondaryLabelColor, .secondary)
            if agent != .asking, let program, let image = AgentGlyph.image(program) {
                let side = glyph + 1
                scene.image("agent:" + program, in: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side),
                            tint: ink, cache: p.cache, scale: p.scale) { image }
            } else {
                scene.symbol(agent == .asking ? "questionmark" : "sparkle", center: center, size: glyph, weight: badge ? .bold : .medium,
                             color: ink, cache: p.cache, scale: p.scale)
            }
        }

        // MARK: Menus

        private func item(_ title: String, enabled: Bool = true, on: Bool = false, symbol: String? = nil,
                          _ run: @escaping @MainActor () -> Void) -> NSMenuItem {
            let action = MenuAction(run)
            let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
            (item.target, item.representedObject) = (action, action) // the item keeps it: a target is not retained
            item.isEnabled = enabled
            item.state = on ? .on : .off
            item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            return item
        }

        /// The new choices as `Workspace.newChoices` lists them.
        private func add(_ choices: [NewChoice], to menu: NSMenu) {
            for choice in choices {
                if choice.parted { menu.addItem(.separator()) }
                menu.addItem(item(choice.title, enabled: choice.enabled, symbol: choice.symbol, choice.run))
            }
        }

        /// A row's "+": what to open there, below it.
        func popUp(_ index: Int, below rect: CGRect) {
            guard let view, let menu = newMenu(index) else { return }
            menu.popUp(positioning: nil, at: CGPoint(x: rect.minX, y: rect.maxY + 2), in: view)
        }

        /// What a host's or a project's "+" offers, as `Workspace.newChoices` lists it.
        func newMenu(_ index: Int) -> NSMenu? {
            guard refs.indices.contains(index) else { return nil }
            let choices: [NewChoice]
            switch refs[index] {
            case .host(let row, _, _): choices = workspace.newChoices(on: row.id)
            case .project(let project, _): choices = workspace.newChoices(in: project)
            default: return nil
            }
            let menu = NSMenu()
            menu.autoenablesItems = false
            add(choices, to: menu)
            return menu
        }

        func menu(_ index: Int) -> NSMenu? {
            guard refs.indices.contains(index) else { return nil }
            let menu = NSMenu(), workspace = workspace, parent = parent
            menu.autoenablesItems = false
            switch refs[index] {
            case .group(let folder):
                menu.addItem(item("Rename…") { workspace.naming = GroupNaming(folder: folder, name: folder.name) })
                menu.addItem(item("Delete Group…") { parent.deleteGroup(folder) })
            case .host(let row, _, _):
                menu.addItem(item("New Terminal Tab") { workspace.openTab(for: Dragged(kind: .host, id: row.id)) })
                if row.id == Workspace.thisMac { menu.addItem(item("Add Project…") { workspace.addProject() }) }
                guard let host = row.host else { break }
                menu.addItem(item("New Files Tab") { workspace.connect(to: host, files: true) })
                menu.addItem(.separator())
                menu.addItem(item("Edit…") { workspace.editing = host })
                menu.addItem(item("Duplicate") { workspace.change("Couldn’t Duplicate the Host") { try await workspace.duplicate(host) } })
                let groups = NSMenu()
                groups.autoenablesItems = false
                groups.addItem(item("None", on: host.folderID == nil) { parent.regroup(host, nil) })
                for folder in workspace.folders.filter({ $0.objectType == .connection && $0.deletedAt == nil })
                    .sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                    groups.addItem(item(folder.name, on: host.folderID == folder.id) { parent.regroup(host, folder.id) })
                }
                groups.addItem(.separator())
                groups.addItem(item("New Group…") { workspace.naming = GroupNaming(host: host) })
                let move = NSMenuItem(title: "Move to Group", action: nil, keyEquivalent: "")
                move.submenu = groups
                menu.addItem(move)
                menu.addItem(.separator())
                menu.addItem(item("Delete…") { parent.deleteHost(host) })
            case .session(let item, let shown):
                let count = item.sessions.count
                menu.addItem(self.item("Rename…") { workspace.renaming = shown.id })
                menu.addItem(self.item(count == 1 ? "Close" : "Close \(count) Sessions") { item.sessions.forEach { workspace.close($0.id) } })
            case .project(let project, _):
                let ports = workspace.ports(of: project), kept = workspace.pinned.contains(project.id)
                let inside = workspace.sessions.values.filter { workspace.project(of: $0) === project }
                let shell = inside.first { $0.editor == nil && !$0.showsFiles && $0.web == nil }
                add(workspace.newChoices(in: project), to: menu)
                menu.addItem(.separator())
                if let any = shell ?? inside.first { menu.addItem(item("Review Changes", enabled: project.changed > 0) { workspace.review(any) }) }
                if let shell {
                    for port in ports { menu.addItem(item("Open Preview of localhost:\(port)") { workspace.preview(port, beside: shell) }) }
                }
                menu.addItem(.separator())
                menu.addItem(item(kept ? "Remove from Sidebar" : "Keep in Sidebar") { workspace.pin(project, !kept) })
            case .live(let row):
                menu.addItem(item("Open Here") { workspace.join(row) })
                menu.addItem(item("End Session") { workspace.endLive(row) })
            case .need, .none:
                return nil
            }
            return menu
        }

        // MARK: Drags out and in

        /// A host or a session, as the SwiftUI rows' `.draggable` wrote it: `Dragged` as JSON (`CodableRepresentation`
        /// encodes with a plain `JSONEncoder`) under its own type, which the panes, the strip and the groups read.
        func payload(_ index: Int) -> (item: NSPasteboardItem, title: String, symbol: String)? {
            guard refs.indices.contains(index) else { return nil }
            let dragged: Dragged, title: String, symbol: String
            switch refs[index] {
            case .host(let row, _, _):
                (dragged, title, symbol) = (Dragged(kind: .host, id: row.id), row.name, row.host == nil ? "laptopcomputer" : "server.rack")
            case .session(_, let shown):
                (dragged, title, symbol) = (Dragged(kind: .session, id: shown.id), looks[index].title, shown.symbol)
            default: return nil
            }
            guard let data = try? JSONEncoder().encode(dragged) else { return nil }
            let item = NSPasteboardItem()
            item.setData(data, forType: Dragged.pasteboardType)
            return (item, title, symbol)
        }

        /// What follows the pointer: the row's icon and name in a `DragChip`, in the view's appearance.
        func chip(_ index: Int) -> NSImage? {
            guard let (_, title, symbol) = payload(index), let view else { return nil }
            var image: NSImage?
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let renderer = ImageRenderer(content: DragChip(title: title, systemImage: symbol).environment(\.colorScheme, dark ? .dark : .light))
                renderer.scale = view.window?.backingScaleFactor ?? 2
                image = renderer.nsImage
            }
            return image
        }

        /// A host dropped anywhere on a group joins it; on the hosts in none, it leaves its group. The section is
        /// outlined while anything of the app's is over it, as `isTargeted` did.
        func drop(_ phase: DropPhase, _ info: any NSDraggingInfo, _ row: Int?) -> NSDragOperation {
            let zone = row.flatMap { look($0)?.zone }
            let dragged = info.draggingPasteboard.data(forType: Dragged.pasteboardType).flatMap { try? JSONDecoder().decode(Dragged.self, from: $0) }
            func leave() { if let outlined = workspace.dropTarget, zones[outlined] != nil { workspace.dropTarget = nil } }
            guard phase != .exited, let zone, let dragged else {
                leave()
                return []
            }
            if phase != .performed {
                if workspace.dropTarget != zone { workspace.dropTarget = zone }
                return .copy
            }
            guard dragged.kind == .host, let host = workspace.connections.first(where: { $0.id == dragged.id }) else { return [] }
            parent.regroup(host, zone.isEmpty ? nil : zone)
            return .copy
        }

        // MARK: Renaming

        func startEditing(_ id: String) {
            editing = id
            view?.setNeedsFrame()
            // After the menu or the click that started it hands the keys back.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, editing == id, let view, let list, let index = session(id), case let .session(item, shown) = refs[index],
                      let look = look(index) else { return }
                list.reveal(index)
                let rect = list.rect(ofRow: index), box = box(rect)
                let titleX = box.minX + HomeLayout.inset(look.level) + Theme.treeSlot + 4 + Theme.treeIcon + 4
                let font = SidebarCanvas.Fonts.body, height = ceil(font.ascender - font.descender + font.leading) + 4
                let title = item.tab?.name ?? workspace.label(of: shown), workspace = workspace
                // A field draws its text 2 points in from its edges: it starts where the title was drawn.
                let slot = box.maxX - 4 - Theme.paneButton
                let frame = CGRect(x: titleX - 2, y: rect.midY - height / 2, width: slot - (4 + 4 + 4) - titleX + 2, height: height)
                view.setNeedsFrame()
                view.edit(title, in: frame, font: font, placeholder: shown.showsFiles ? "Files" : shown.title) { [weak self] typed in
                    guard let self, editing == id else { return }
                    editing = nil
                    view.setNeedsFrame()
                    // What is typed names the session; left as it was, it keeps the name its shell gives it.
                    if let typed, typed != title { workspace.rename(id, to: typed) }
                    if workspace.renaming == id { workspace.renaming = nil }
                    // Return or Escape gives the keys back to the pane; a click elsewhere keeps them where it went.
                    if NSApp.currentEvent?.type == .keyDown { workspace.focusActive() }
                }
            }
        }

        func stopEditing() {
            guard editing != nil else { return }
            editing = nil
            view?.endEditing(commit: false)
            view?.setNeedsFrame()
        }
    }
}
