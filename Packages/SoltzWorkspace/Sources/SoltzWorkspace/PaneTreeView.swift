// SPDX-License-Identifier: AGPL-3.0-only
// Native replacement for components/panes/PaneView.tsx + ResizeHandle.tsx.
// Panes are laid out flat (one ForEach keyed by session id) from computed frames instead of nested
// split views, so splitting, closing or moving a pane never re-creates the other panes' content
// (a terminal's view and scrollback survive any restructure or maximize).
import SwiftUI

/// Gap between panes; the system separator line fills it.
public let paneGap: CGFloat = 1
/// Grab area of a divider, centred on the gap and overlapping the panes beside it.
let dividerHitThickness: CGFloat = 7
private let paneTreeSpace = "SoltzPaneTree"
// shortcut: SDK 27 makes `@State` a macro whose plugin (SwiftUIMacros) ships only with Xcode; this alias reaches the
// property wrapper directly, as SoltzHostsUI does. Go back to `@State` once builds have Xcode.
private typealias ViewState<Value> = SwiftUI.State<Value>

public struct PaneFrame: Equatable, Sendable {
    public let leaf: LeafNode
    public let frame: CGRect
    /// Behind a maximized pane: stays alive at its normal frame but is not shown or hit-tested.
    public let hidden: Bool
}

public struct DividerFrame: Equatable, Sendable {
    public let splitId: String
    public let direction: SplitDirection
    public let ratio: Double
    /// The gap between the split's two sides.
    public let frame: CGRect
    /// The whole split, which a drag position is measured against.
    public let bounds: CGRect
}

/// Frames for every pane and divider of a tree in `rect`. A maximized pane fills `rect`,
/// the rest are hidden and no dividers are shown, like upstream.
public struct PaneLayout: Equatable, Sendable {
    public private(set) var panes: [PaneFrame] = []
    public private(set) var dividers: [DividerFrame] = []

    public init(_ root: PaneNode, in rect: CGRect, maximizedPaneId: String? = nil, gap: CGFloat = paneGap) {
        place(root, in: rect, gap: gap)
        guard let maximizedPaneId, root.contains(pane: maximizedPaneId) else { return }
        panes = panes.map { pane in
            pane.leaf.id == maximizedPaneId
                ? PaneFrame(leaf: pane.leaf, frame: rect, hidden: false)
                : PaneFrame(leaf: pane.leaf, frame: pane.frame, hidden: true)
        }
        dividers = []
    }

    private mutating func place(_ node: PaneNode, in rect: CGRect, gap: CGFloat) {
        switch node {
        case .leaf(let leaf):
            panes.append(PaneFrame(leaf: leaf, frame: rect, hidden: false))
        case .split(let split):
            let edge: CGRectEdge = split.direction == .h ? .minXEdge : .minYEdge
            let length = split.direction == .h ? rect.width : rect.height
            // Whole points keep terminal text on the pixel grid.
            let firstLength = (max(0, length - gap) * split.ratio).rounded()
            let (first, rest) = rect.divided(atDistance: firstLength, from: edge)
            let (gapRect, second) = rest.divided(atDistance: gap, from: edge)
            dividers.append(DividerFrame(splitId: split.id, direction: split.direction, ratio: split.ratio, frame: gapRect, bounds: rect))
            place(split.first, in: first, gap: gap)
            place(split.second, in: second, gap: gap)
        }
    }
}

/// The ratio that puts a divider's centre at `point` (the store clamps it to 0.1...0.9).
public func splitRatio(at point: CGPoint, in bounds: CGRect, direction: SplitDirection, gap: CGFloat = paneGap) -> Double {
    let horizontal = direction == .h
    let length = (horizontal ? bounds.width : bounds.height) - gap
    guard length > 0 else { return 0.5 }
    return ((horizontal ? point.x - bounds.minX : point.y - bounds.minY) - gap / 2) / length
}

/// Renders the active split tab of `store`. `content` builds one pane's view for a session id; `hidden` is a pane
/// that is in the window unseen, behind a maximized one or in another tab.
public struct PaneTreeView<Content: View>: View {
    private let store: LayoutStore
    private let motion: Animation?
    private let content: (String, Bool) -> Content

    /// `motion` fades a divider's grip in under the pointer; nil shows it at once.
    public init(store: LayoutStore, motion: Animation? = nil,
                @ViewBuilder content: @escaping (_ sessionId: String, _ hidden: Bool) -> Content) {
        self.store = store
        self.motion = motion
        self.content = content
    }

    public var body: some View {
        GeometryReader { proxy in
            if let root = store.root {
                let area = CGRect(origin: .zero, size: proxy.size)
                let layout = PaneLayout(root, in: area, maximizedPaneId: store.maximizedPaneId)
                // The other tabs' panes stay in the window, unseen at the places they have there, so changing tab
                // is a fade. Built and taken down with each change, three panes held the main thread a tenth of a
                // second each way. In the tabs' own order, whichever is shown: a pane keeps its place among the views.
                // shortcut: every tab's panes stay; with dozens of tabs that is their memory. Keep the last few shown
                // if it bites.
                let panes: [PaneFrame] = {
                    if store.splitTabs.count <= 1 { return layout.panes }
                    let shown = Set(layout.panes.map(\.leaf.sessionId))
                    let active = store.splitTabs.firstIndex { $0.id == store.activeSplitTabId } ?? store.splitTabs.endIndex
                    let unseen = { (tabs: ArraySlice<SplitTab>) in
                        tabs.flatMap { PaneLayout($0.root, in: area, maximizedPaneId: $0.maximizedPaneId).panes }
                            .filter { !shown.contains($0.leaf.sessionId) }.map { PaneFrame(leaf: $0.leaf, frame: $0.frame, hidden: true) }
                    }
                    return unseen(store.splitTabs[..<active]) + layout.panes + unseen(store.splitTabs.dropFirst(active + 1))
                }()
                ZStack(alignment: .topLeading) {
                    ForEach(panes, id: \.leaf.sessionId) { pane in
                        content(pane.leaf.sessionId, pane.hidden)
                            .frame(width: pane.frame.width, height: pane.frame.height)
                            .opacity(pane.hidden ? 0 : 1)
                            .allowsHitTesting(!pane.hidden)
                            .accessibilityHidden(pane.hidden)
                            .zIndex(pane.hidden ? 0 : 1)
                            .offset(x: pane.frame.minX, y: pane.frame.minY)
                            .transition(PaneTransition())
                    }
                    ForEach(layout.dividers, id: \.splitId) { divider in
                        PaneDivider(divider: divider, motion: motion) { ratio, live in
                            store.setRatio(divider.splitId, ratio, live: live)
                        }
                        .zIndex(2)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .coordinateSpace(.named(paneTreeSpace))
            }
        }
    }
}

/// Fades a newly inserted pane in smoothly, and hides a removed pane immediately (without an animated fade-out)
/// so a pane moving into FloatingPanes never lingers as an empty glass ghost while its TerminalView reparents.
private struct PaneTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase == .willAppear ? 0 : 1)
            .opacity(phase == .didDisappear ? 0 : 1)
            .animation(nil, value: phase == .didDisappear)
    }
}

private struct PaneDivider: View {
    let divider: DividerFrame
    let motion: Animation?
    let setRatio: (Double, Bool) -> Void
    @ViewState private var hovering = false
    @GestureState private var dragging = false

    var body: some View {
        let horizontal = divider.direction == .h
        let frame = divider.frame
        // A hit area (the panes draw themselves as cards, so the gap between them is the visible divider), and a
        // grip in the gap while the pointer is over it or drags it.
        Color.clear
        .frame(width: horizontal ? dividerHitThickness : frame.width, height: horizontal ? frame.height : dividerHitThickness)
        .overlay {
            Capsule().fill(.tertiary)
                .frame(width: horizontal ? 3 : 32, height: horizontal ? 32 : 3)
                .opacity(hovering || dragging ? 1 : 0)
                .animation(motion, value: hovering || dragging)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .pointerStyle(horizontal ? .columnResize : .rowResize)
        .onHover { hovering = $0 }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(paneTreeSpace))
                .updating($dragging) { _, dragging, _ in dragging = true }
                .onChanged { drag in
                    setRatio(splitRatio(at: drag.location, in: divider.bounds, direction: divider.direction), true)
                }
                .onEnded { drag in
                    setRatio(splitRatio(at: drag.location, in: divider.bounds, direction: divider.direction), false)
                }
        )
        .onTapGesture(count: 2) { withAnimation(motion) { setRatio(0.5, false) } }
        .accessibilityElement()
        .accessibilityLabel("Pane divider")
        .accessibilityValue("\(Int((divider.ratio * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: setRatio(divider.ratio + 0.05, false)
            case .decrement: setRatio(divider.ratio - 0.05, false)
            default: break
            }
        }
        .offset(x: horizontal ? frame.midX - dividerHitThickness / 2 : frame.minX,
                y: horizontal ? frame.minY : frame.midY - dividerHitThickness / 2)
    }
}
