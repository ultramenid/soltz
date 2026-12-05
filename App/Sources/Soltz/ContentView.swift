// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzFilesUI
import SoltzHostsUI
import SoltzModel
import SoltzTerminal
import SoltzWorkspace
import SwiftUI

/// The main window: the sidebar's hosts card and, beside it, the workspace of the host picked there, over the blurred
/// desktop. Every host's sessions keep running whichever is shown.
/// The window's popups, each a sheet (`SheetCards` draws its card): apart from `ContentView`'s body, which the
/// compiler could not type-check in time with them in it.
private struct Popups: ViewModifier {
    @Bindable var workspace: Workspace

    func body(content: Content) -> some View {
        content
            .sheet(item: $workspace.newHost) { NewHostCanvasView(form: $0) }
            .sheet(item: $workspace.connectForm) { QuickConnectCanvasView(form: $0).glassSheet() }
            .sheet(item: $workspace.editing) { EditHostCanvasView(host: $0) }
            .sheet(item: $workspace.naming) { GroupSheetCanvas(form: $0) }
            .sheet(isPresented: $workspace.showingSettings) { SettingsSheetCanvas() }
            // One conflict question for the window, whichever files pane a copy came from.
            .transferConflicts(workspace.transfers) { AnyView(ConflictCanvasView(pending: $0, resolve: $1)) }
            .sheet(isPresented: $workspace.vaultLocked) { UnlockVaultCanvasView().glassSheet() }
    }
}

struct ContentView: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        @Bindable var workspace = workspace
        HStack(spacing: 0) {
            // In line with the pane cards beside it: their top, and the window's margin on the other edges.
            HomeView()
                .padding(.leading, Theme.paneMargin).padding(.top, Theme.paneGap / 2).padding(.bottom, Theme.paneMargin)
                // Hidden, it stands off the window's left edge as it was left, and the panes have its place.
                .padding(.leading, workspace.sidebarHidden ? -(Theme.paneMargin + Theme.sidebarWidth) : 0)
                .opacity(workspace.sidebarHidden ? 0 : 1)
                .allowsHitTesting(!workspace.sidebarHidden)
                .accessibilityHidden(workspace.sidebarHidden)
            Group {
                if let key = workspace.shown {
                    WorkspaceView(key: key).transition(Theme.paneArrival)
                } else {
                    EmptyWorkspaceHint()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(Theme.motion, value: workspace.shown)
            .overlay(alignment: .bottomTrailing) { FloatingPanes() }
        }
        .frame(minWidth: 760, minHeight: 480)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                let title = workspace.sidebarHidden ? "Show Sidebar" : "Hide Sidebar"
                Button(title, systemImage: "sidebar.left") { workspace.setSidebar(hidden: !workspace.sidebarHidden) }
                    .help(title)
            }
            ToolbarItem(placement: .navigation) {
                if let key = workspace.shown {
                    Text(workspace.name(of: key)).font(Theme.chromeStrong).lineLimit(1).padding(.horizontal, 4)
                        .contentTransition(.opacity)
                } else {
                    // An empty item keeps the bar at a workspace's height: the sidebar stays put when one opens.
                    Color.clear.frame(width: 1, height: 1)
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .background { WindowBackdrop().ignoresSafeArea() }
        .background { SettingsBridge() }
        .modifier(Popups(workspace: workspace))
        .alert(workspace.failure?.title ?? "", isPresented: Binding(
            get: { workspace.failure != nil }, set: { if !$0 { workspace.failure = nil } }
        )) {} message: {
            Text(workspace.failure?.message ?? "")
        }
        .alert(workspace.updateNotice?.title ?? "", isPresented: Binding(
            get: { workspace.updateNotice != nil }, set: { if !$0 { workspace.updateNotice = nil } }
        ), presenting: workspace.updateNotice) { notice in
            if let release = notice.release {
                Button("Download") { workspace.updates.open(release) }
                Button("Later", role: .cancel) {}
            }
        } message: { notice in
            Text(notice.message)
        }
        .background { HostKeyQuestion() }
        .overlay { SheetCard() }
        .focusedSceneValue(\.workspace, workspace)
        .task {
            AppDelegate.openAtOwnSize()
            workspace.installKeyMonitor()
            workspace.startNetworkWatch()
            if !(Smoke.requested || E2E.requested || Snapshot.requested) { workspace.startNotices() } // no test run asks to notify
            await workspace.openVault()
            await workspace.reload()
            workspace.reopenWorkspace()
            await workspace.updates.checkDaily()
            if Smoke.requested { await Smoke.run(workspace) }
            if E2E.requested { await E2E.run(workspace) }
            if Snapshot.requested { await Snapshot.run(workspace) }
        }
    }
}

/// Bridges `@AppStorage` preferences to the app and shared Ghostty controller without invalidating `ContentView` on
/// settings changes.
private struct SettingsBridge: View {
    @Environment(Workspace.self) private var workspace
    @AppStorage(SettingsKey.appearance) private var appearance = AppearanceSetting.system
    @AppStorage(SettingsKey.fontFamily) private var fontFamily = ""
    @AppStorage(SettingsKey.fontSize) private var fontSize = Theme.terminalSize
    @AppStorage(SettingsKey.lineHeight) private var lineHeight = Theme.terminalLineHeight
    @AppStorage(SettingsKey.agents) private var agents = false
    @AppStorage(SettingsKey.paneControl) private var paneControl = false
    @ViewState private var fontTask: Task<Void, Never>?

    var body: some View {
        let nextFont = TerminalFont(family: fontFamily, size: fontSize, lineHeight: lineHeight)
        Color.clear
            // One appearance for the whole app, from Settings: set per page or per window, the sidebar, the terminals,
            // the file panes and the popups over them fell out of step with each other.
            .onChange(of: appearance, initial: true) {
                ControlLook.motion = Theme.motion == nil ? nil : 0.3 // the canvas's controls move as the app does: not in test runs
                NSApp.appearance = $1.appearance
                SoltzTerminalModel.syncAppearance()
            }
            .onChange(of: agents, initial: true) { old, on in
                workspace.serveAgents(on)
                workspace.setUpAgents(on, changed: old != on)
            }
            .onChange(of: paneControl, initial: true) {
                workspace.panesAllowed = $1
                workspace.servePanes()
            }
            .onChange(of: nextFont, initial: true) { old, next in
                fontTask?.cancel()
                if old == next || old.family != next.family || old.size != next.size {
                    workspace.font = next
                } else {
                    // Debounce continuous line-height slider drags so Ghostty config isn't rewritten 60 times/sec.
                    fontTask = Task {
                        try? await Task.sleep(for: .milliseconds(60))
                        guard !Task.isCancelled else { return }
                        workspace.font = next
                    }
                }
            }
    }
}

/// Isolated empty-state hint so `SheetCards.shared.frame` changes never invalidate `ContentView`.
private struct EmptyWorkspaceHint: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let hiddenBySheet = SheetCards.shared.frame != nil
        // It steps back while a popup's card is up: it showed through the card's edge.
        EmptyHintCanvas()
            .opacity(hiddenBySheet ? 0 : 1).transition(.opacity)
            .animation(Theme.motion, value: hiddenBySheet)
            // A host dragged here from the sidebar opens its tab.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .dropDestination(for: Dragged.self) { drags, _ in
                return drags.first.map(workspace.openTab(for:)) ?? false
            }
            .overlay { FileDrop(onOver: { _ in }, onDrop: { workspace.openDropped($0, .tab) }) }
    }
}

/// The window's backdrop: AppKit's Liquid Glass (`NSGlassEffectView`, regular style) filling a
/// non-opaque window, so what is behind shows through, blurred. (`containerBackground(_:for: .window)` with a material
/// left the window opaque, and a behind-window `NSVisualEffectView` read as a flat fill.) Under the glass, Settings'
/// Blur and Transparency (`Layers`).
struct WindowBackdrop: NSViewRepresentable {
    @AppStorage(SettingsKey.blur) private var blur = 0.0
    @AppStorage(SettingsKey.transparency) private var transparency = 1.0

    func makeNSView(context _: Context) -> Layers { Layers() }

    func updateNSView(_ view: Layers, context _: Context) { view.set(blur: blur, transparency: transparency) }

    /// What lies under everything in the window, from the bottom: Settings' Transparency, Settings' Blur, the glass.
    /// The glass has no strength to set, and what it shows is what is under it in the window and behind the window,
    /// so both settings are layers under it there, and every glass over them, the cards' too, has them.
    /// - Transparency is the window's own background colour, as solid as the setting says: with it the desktop
    ///   comes through that much less. (A tint on the glass changes its colour and keeps all of the desktop.)
    /// - Blur is clear glass, up to `Theme.blurLayers` of it: glass blurs what glass under it shows, and clear glass
    ///   does it without darkening. No variant of the glass blurs more by itself, and a blur behind the window
    ///   (`CGSSetWindowBackgroundBlurRadius`, a behind-window `NSVisualEffectView`, in this window or in one under it)
    ///   never reaches the glass, though the window server is paid for it.
    /// A layer that is not asked for is hidden, and costs nothing.
    final class Layers: NSView {
        private(set) var fill = NSBox()
        private(set) var soft = (0..<Theme.blurLayers).map { _ in NSGlassEffectView() }
        private let glass = Backdrop()

        init() {
            super.init(frame: .zero)
            fill.boxType = .custom
            fill.borderWidth = 0
            fill.fillColor = .windowBackgroundColor
            soft.forEach { $0.style = .clear }
            for view in [fill] + soft + [glass] {
                view.frame = bounds
                view.autoresizingMask = [.width, .height]
                addSubview(view)
            }
            set(blur: 0, transparency: 1)
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { fatalError("not in a nib") }

        func set(blur: Double, transparency: Double) {
            func show(_ view: NSView, _ amount: Double) {
                let amount = min(max(amount, 0), 1)
                if view.alphaValue != amount { view.alphaValue = amount }
                if view.isHidden != (amount == 0) { view.isHidden = amount == 0 }
            }
            show(fill, 1 - transparency)
            // The setting's whole layers, and the next one as far in as what is left of it.
            let layers = min(max(blur, 0), 1) * Double(soft.count)
            for (index, view) in soft.enumerated() { show(view, layers - Double(index)) }
        }
    }

    final class Backdrop: NSGlassEffectView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.isOpaque = false
            window?.backgroundColor = .clear
        }
    }
}

/// The window's one host-key question, for whichever session meets a changed key. A view of its own so that only a
/// conflict redraws it: an alert redrawn along with the window or a pane (whose title changes with every prompt)
/// dismissed the alert on screen, and this one then answered Cancel by itself.
private struct HostKeyQuestion: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let session = workspace.sessions.values.filter { $0.conflict != nil }.min { $0.id < $1.id }
        Color.clear.hostKeyAlert(session, host: session?.args?["host"]?.string ?? "", core: workspace.core)
    }
}

// MARK: - Tabs

/// The tab on screen: its panes as cards, the transfers of a files tab, and the strip of every host's tabs below. The
/// host's name is in the top bar (the window toolbar, whose items are Liquid Glass by themselves).
private struct WorkspaceView: View {
    let key: String
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let showsFiles = workspace.layout.root?.sessionIds.contains { workspace.sessions[$0]?.showsFiles == true } == true
        VStack(spacing: 0) {
            PaneTreeView(store: workspace.layout, motion: Theme.motion) { sessionId, hidden in
                if let session = workspace.sessions[sessionId] {
                    PaneCard(session: session, hidden: hidden)
                }
            }
            // Panes glide to their places when one is split off, closed, maximized or its tab changes; dragging a
            // divider is not animated, it follows the pointer.
            .animation(Theme.motion, value: workspace.layout.root?.structureKey)
            .animation(Theme.motion, value: workspace.layout.maximizedPaneId)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { workspace.paneArea = $0 }
            .padding(.horizontal, Theme.paneMargin - Theme.paneGap / 2)
            // Copies to and from the hosts, under the files they are about. (Nothing while there are none.)
            if showsFiles {
                TransfersCanvas(queue: workspace.transfers)
                    .padding(.horizontal, Theme.paneMargin).padding(.top, Theme.paneGap / 2).transition(.opacity)
            }
            BottomBar()
        }
        .animation(Theme.motion, value: showsFiles)
        .environment(\.filesStyle, .soltz)
    }
}

/// The floating panes: each a small card over the corner of the main panel, above the tabs, whatever tab is on
/// screen, its session live in it. It goes back among the panes from its button, or dragged there by its header;
/// minimized, it is a capsule in the same corner, and a click brings its card back.
private struct FloatingPanes: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        HStack(alignment: .bottom, spacing: Theme.paneGap) {
            ForEach(workspace.floating.compactMap { workspace.sessions[$0] }, id: \.id) { session in
                FloatingPaneSlot(session: session, minimized: workspace.minimized.contains(session.id))
                    .transition(InstantRemoval())
            }
        }
        .padding(.trailing, Theme.paneMargin + Theme.paneGap).padding(.bottom, Theme.bottomBar + Theme.paneGap)
        .animation(Theme.motion, value: workspace.floating)
        .animation(Theme.motion, value: workspace.minimized)
        .environment(\.filesStyle, .soltz)
    }
}

/// Fades in on insertion and disappears immediately on removal (no animated fade-out leaving an empty glass shell
/// while the single TerminalView reparents back into the pane tree).
private struct InstantRemoval: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase == .willAppear ? 0 : 1)
            .opacity(phase == .didDisappear ? 0 : 1)
            .animation(nil, value: phase == .didDisappear)
    }
}

/// Keeps a minimized floating pane's `PaneCard` mounted (hidden and paused) at its 400×250 frame so Ghostty's app
/// mailbox never stalls while minimized and restoring never rebuilds or reflows the terminal.
private struct FloatingPaneSlot: View {
    let session: TerminalSession
    let minimized: Bool
    @Environment(Workspace.self) private var workspace

    var body: some View {
        // Real ZStack (not Group) so `.overlay` keeps a single persistent PaneCard identity across minimize/restore.
        ZStack(alignment: .bottomTrailing) {
            if minimized {
                MinimizedCapsuleCanvas(title: workspace.label(of: session), symbol: session.symbol) {
                    workspace.setMinimized(session.id, false)
                }
                .transition(Theme.paneArrival) // a fade: a scale gave the canvas a new size each frame
            } else {
                Color.clear.frame(width: Theme.floatingPane.width, height: Theme.floatingPane.height)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            PaneCard(session: session, floating: true, hidden: minimized)
                .frame(width: Theme.floatingPane.width, height: Theme.floatingPane.height)
                // Lifted off the panes under it, which are the same glass: the one shadow in the app, in the
                // scrim's colour.
                .background {
                    if !minimized {
                        RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous)
                            .fill(Color(nsColor: .shadowColor).opacity(Theme.scrim)).blur(radius: 16).offset(y: 6)
                            .transition(.opacity)
                    }
                }
                .opacity(minimized ? 0 : 1)
                .allowsHitTesting(!minimized)
                .accessibilityHidden(minimized)
        }
    }
}

/// One pane: a session's terminal in a card with a header (title, directory, split, maximize, float, close), or its
/// host's files (`FilesPane`, a card of its own), and the connecting or ended state over either. `floating`, it is a
/// floating one's card (`FloatingPanes`): no part of a split.
struct PaneCard: View {
    let session: TerminalSession
    var floating = false
    /// In the window unseen, behind a maximized pane or in another tab: it takes no drag and its terminal is hidden.
    var hidden = false
    @Environment(Workspace.self) private var workspace
    /// Narrower than `Theme.paneNarrow` (the window was made small, or a divider dragged): the header sheds buttons.
    @ViewState private var narrow = false

    var body: some View {
        let layout = workspace.layout
        let isActive = floating || layout.root?.findLeaf(layout.activePaneId)?.sessionId == session.id
        let isSplit = !floating && layout.root?.isSplit == true
        let shape = RoundedRectangle(cornerRadius: Theme.paneRadius, style: .continuous)
        Group {
            if let page = session.editor {
                ClickObserving(content: EditorPane(session: session, page: page),
                               unseen: hidden,
                               onClick: { workspace.activatePane(of: session.id) })
            } else if let page = session.web {
                ClickObserving(content: WebPane(session: session, page: page),
                               unseen: hidden,
                               onClick: { workspace.activatePane(of: session.id) })
            } else if session.showsFiles {
                // In a hosting view of its own so that a click anywhere in it makes the pane active (`ClickObserving`).
                ClickObserving(content: FilesPane(session: session)
                                   .environment(workspace).environment(\.filesStyle, .soltz),
                               unseen: hidden,
                               onClick: { workspace.activatePane(of: session.id) })
            } else {
                VStack(spacing: 0) {
                    PaneHeaderCanvas(session: session, floating: floating, isSplit: isSplit, narrow: narrow, hidden: hidden)
                    SoltzTerminalView(session.terminal, unseen: hidden, animated: Theme.motion != nil) {
                        workspace.activatePane(of: session.id)
                    }
                    .overlay(alignment: .topTrailing) { if !hidden { FindBarCanvas(session: session) } }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
            }
        }
        // The same glass as the sidebar's hosts card, kept mounted so switching back to a tab never rebuilds
        // NSGlassEffectView synchronously on the main thread. Round the content, not in it: an editor's, a page's or
        // a files pane's content keeps its size while the pane glides (`ClickObserving`), and its card waited with it.
        .glassEffect(.regular, in: shape)
        // Which pane of a split has the keys: the others step back, and the outline moves to it. A page does not: it
        // is opaque, and faded it lets the glass through it.
        .opacity(isActive || !isSplit || session.web != nil ? 1 : Theme.paneUnfocused)
        .overlay {
            if isActive && isSplit {
                shape.strokeBorder(.primary.opacity(Theme.paneOutline), lineWidth: 1).allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(Theme.motion, value: isActive && isSplit)
        .animation(Theme.motion, value: isActive || !isSplit)
        .overlay(alignment: .bottom) { PaneStateCanvas(session: session, hidden: hidden) }
        // A host or a session dragged here from the sidebar is new work beside this pane; a tab dragged here from
        // the strip joins it, and so does another pane, dragged by its header (`PaneDrop` takes the drag).
        // Keep `PaneDrop` mounted and toggle `isHidden` so switching tabs or maximizing never reallocates NSViews.
        .overlay {
            if !floating {
                PaneDrop(hidden: hidden, onDragOver: dragOver, onDrop: drop, onFilesOver: filesOver, onFilesDrop: dropFiles).allowsHitTesting(false)
            }
        }
        .overlay { if !floating { PaneDropOverlay(sessionID: session.id, shape: shape) } }
        .onGeometryChange(for: Bool.self) { $0.size.width < Theme.paneNarrow } action: { narrow = $0 }
        .padding(floating ? 0 : Theme.paneGap / 2)
    }

    /// The app's drag is over this pane, there, or left it (neither). False when it cannot land here. Told on every
    /// move of the pointer, so nothing is set that is set already.
    private func dragOver(_ drag: Dragged?, _ zone: PaneDrop.Zone?) -> Bool {
        let mine = Workspace.panel + session.id
        guard let drag, let zone, workspace.lands(drag, on: session.id) else {
            if let drag, workspace.dropTarget != nil { Workspace.drags.notice("a \(drag.kind.rawValue, privacy: .public) cannot land on this pane") }
            if workspace.dropTarget == mine { workspace.dropTarget = nil }
            return false
        }
        if workspace.dropTarget != mine { workspace.dropTarget = mine }
        if workspace.dropSide != side(drag, zone) { workspace.dropSide = side(drag, zone) }
        return true
    }

    /// Where a drop there goes: beside the pane, on its nearest side; none for a pane held over the middle, which
    /// changes places with this one.
    private func side(_ drag: Dragged, _ zone: PaneDrop.Zone) -> SplitPosition? {
        drag.kind == .pane && zone.middle ? nil : zone.side
    }

    private func drop(_ drag: Dragged, _ zone: PaneDrop.Zone) -> Bool {
        let side = side(drag, zone)
        let taken = side.map { workspace.openPane(for: drag, beside: session.id, $0) } ?? workspace.swap(drag, with: session.id)
        Workspace.drags.notice("a \(drag.kind.rawValue, privacy: .public) dropped on a pane, \(side?.rawValue ?? "middle", privacy: .public): \(taken ? "taken" : "refused", privacy: .public)")
        return taken
    }

    /// Where files from Finder over the pane go: beside it (`.some(side)`), into its own editor (`.some(nil)`), or to
    /// what is under the catcher (nil): a terminal pastes their paths, a files pane uploads them. Near an edge they
    /// are always a new pane there; a page has no use for them, and a host's editor shows the host's files.
    private func fileTarget(_ urls: [URL], _ zone: PaneDrop.Zone) -> SplitPosition?? {
        if zone.edge || session.web != nil { return .some(zone.side) }
        guard session.editor != nil else { return nil }
        let folder = urls.contains { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        return session.args == nil && !folder ? .some(nil) : .some(zone.side)
    }

    /// Files from Finder are over this pane, there, or left it (neither). False when what is under takes them.
    private func filesOver(_ urls: [URL]?, _ zone: PaneDrop.Zone?) -> Bool {
        let mine = Workspace.panel + session.id
        guard let urls, let zone, let target = fileTarget(urls, zone) else {
            if workspace.dropTarget == mine { workspace.dropTarget = nil }
            return false
        }
        if workspace.dropTarget != mine { workspace.dropTarget = mine }
        if workspace.dropSide != target { workspace.dropSide = target }
        return true
    }

    private func dropFiles(_ urls: [URL], _ zone: PaneDrop.Zone) -> Bool {
        guard let target = fileTarget(urls, zone) else { return false }
        workspace.activatePane(of: session.id)
        guard let side = target else {
            for url in urls { session.editor?.open(url.standardizedFileURL.path(percentEncoded: false), keep: true) }
            return true
        }
        return workspace.openDropped(urls, .beside(side))
    }

    private static let homePath = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false).trimmingCharacters(in: ["/"])

    /// A home-relative path as shells show it.
    static func abbreviated(_ path: String) -> String {
        let home = homePath
        let trimmed = path.trimmingCharacters(in: ["/"])
        if trimmed == home { return "~" }
        return trimmed.hasPrefix(home + "/") ? "~/" + trimmed.dropFirst(home.count + 1) : path
    }
}

/// Isolated drop highlight: mounts `GeometryReader` only while a drag actually targets this pane.
private struct PaneDropOverlay: View {
    let sessionID: String
    let shape: RoundedRectangle
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let over = workspace.dropTarget == Workspace.panel + sessionID
        let side = over ? workspace.dropSide : nil
        Group {
            if over {
                GeometryReader { box in
                    let wide = side == .left || side == .right, tall = side == .top || side == .bottom
                    shape.fill(.tint.opacity(Theme.dropFill)).overlay { shape.strokeBorder(.tint, lineWidth: 2) }
                        .frame(width: wide ? box.size.width / 2 : nil, height: tall ? box.size.height / 2 : nil)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side.map(Self.edge) ?? .center)
                        .transition(.opacity)
                }
                .allowsHitTesting(false)
            }
        }
        .animation(Theme.motion, value: over ? side?.rawValue ?? "middle" : nil)
    }

    private static func edge(_ side: SplitPosition) -> Alignment {
        switch side {
        case .left: .leading
        case .right: .trailing
        case .top: .top
        case .bottom: .bottom
        }
    }
}

/// Shows `content` and reports a click anywhere in it. SwiftUI gestures never see a mouse-down that
/// an AppKit view (the terminal) takes, so the hit test of an enclosing view is watched instead.
// shortcut: a nested hosting view per pane only to see clicks; drop it once SoltzTerminal reports focus changes.
private struct ClickObserving<Content: View>: NSViewRepresentable {
    let content: Content
    /// Given, the content keeps its size while its pane glides to another (`Host.setFrameSize`), and while it is
    /// unseen it is hidden from AppKit too, which offers a drag to a view whatever SwiftUI shows of it.
    var unseen: Bool?
    let onClick: () -> Void

    func makeNSView(context _: Context) -> Host { Host(content) }

    func updateNSView(_ host: Host, context _: Context) {
        host.inner.rootView = content
        (host.unseen, host.onClick) = (unseen, onClick)
    }

    /// The pane's content takes the room it is given. Unanswered, SwiftUI asks Auto Layout what all of it would fit
    /// in, every view in the pane with it, each time the content's own SwiftUI changes anything: each step of a
    /// scroll in an editor, a file list or a page, a sixth of the step's time.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: Host, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class Host: NSView {
        let inner: NSHostingView<Content>
        var onClick: () -> Void = {}
        private var lastClickEventNumber: Int?
        var unseen: Bool? {
            didSet {
                guard unseen != oldValue else { return }
                NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(hide), object: nil)
                if unseen == true {
                    NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settle), object: nil)
                    // Once it has faded: hidden at once, it would be gone before the pane around it.
                    if Theme.motion != nil { perform(#selector(hide), with: nil, afterDelay: 0.35, inModes: [.common]) }
                    else { isHidden = true }
                } else {
                    settle()
                    isHidden = false
                }
            }
        }

        @objc private func hide() {
            if unseen == true { isHidden = true }
        }

        init(_ content: Content) {
            inner = NSHostingView(rootView: content)
            inner.sizingOptions = []
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .never
            clipsToBounds = true
            addSubview(inner)
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { nil }

        override var isFlipped: Bool { true } // the content stays at the top left, whatever size it is kept at

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(hide), object: nil)
                NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settle), object: nil)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        /// Hidden panes do not reflow while the window resizes; visible panes defer during animated glides.
        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            guard unseen != true else {
                NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settle), object: nil)
                return
            }
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settle), object: nil)
            let held = unseen != nil && !inLiveResize && NSEvent.pressedMouseButtons == 0 && Theme.motion != nil
            if held, inner.frame.width > 0 {
                perform(#selector(settle), with: nil, afterDelay: 0.05, inModes: [.common])
            } else {
                settle()
            }
        }

        @objc private func settle() {
            guard unseen != true else { return }
            if inner.frame != bounds { inner.frame = bounds }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            if hit != nil, let event = NSApp.currentEvent, event.type == .leftMouseDown,
               event.eventNumber != lastClickEventNumber
            {
                lastClickEventNumber = event.eventNumber
                let click = onClick
                DispatchQueue.main.async { click() }
            }
            return hit
        }
    }
}

/// Takes the app's own drag (`Dragged`) anywhere over a pane, and says which side of the pane the pointer is nearest.
///
/// It lies over the pane, as an AppKit view that asks for that one type. AppKit offers a drag to the frontmost view
/// that asks for a type it carries, and to no other: under this one the terminal asks for text and files, and the
/// file list for files, which SwiftUI's drag of anything carries a promise of, so the list would be offered the
/// drag and refuse it. (SwiftUI's own drop destination lies behind them all.) Clicks pass through.
private struct PaneDrop: NSViewRepresentable {
    /// Where over the pane the pointer is: the side it is nearest, and whether it is in the middle (the inner two
    /// fifths each way).
    struct Zone {
        let side: SplitPosition
        let middle: Bool
        /// In the outer sixth each way: files from Finder there are a new pane, not the pane's own.
        let edge: Bool
    }

    /// Hidden panes keep their catcher mounted (avoiding NSView teardown on tab switches) while ignoring drags.
    let hidden: Bool
    /// The drag is over the pane, there; neither when it left. False when it cannot land.
    let onDragOver: (Dragged?, Zone?) -> Bool
    /// It was dropped there; false when it cannot land here.
    let onDrop: (Dragged, Zone) -> Bool
    /// Files from Finder are over the pane, there; neither when they left. False when the pane does not take them
    /// there: they go on to the view under it, the terminal or the file list.
    let onFilesOver: ([URL]?, Zone?) -> Bool
    let onFilesDrop: ([URL], Zone) -> Bool

    func makeNSView(context _: Context) -> Catcher {
        let view = Catcher()
        view.isHidden = hidden
        view.registerForDraggedTypes([Dragged.pasteboardType, .fileURL])
        return view
    }

    func updateNSView(_ view: Catcher, context _: Context) {
        if view.isHidden != hidden { view.isHidden = hidden }
        (view.onDragOver, view.onDrop) = (onDragOver, onDrop)
        (view.onFilesOver, view.onFilesDrop) = (onFilesOver, onFilesDrop)
    }

    final class Catcher: NSView {
        var onDragOver: (Dragged?, Zone?) -> Bool = { _, _ in false }
        var onDrop: (Dragged, Zone) -> Bool = { _, _ in false }
        var onFilesOver: ([URL]?, Zone?) -> Bool = { _, _ in false }
        var onFilesDrop: ([URL], Zone) -> Bool = { _, _ in false }
        private var cachedSequence: Int?
        private var cachedDrag: Dragged?
        private var filesSequence: Int?
        private var cachedFiles: [URL] = []
        /// The view under this one that has the files while the pane does not take them: AppKit offers them to this
        /// view alone, so it hands them on, as the system would have.
        private weak var beneath: NSView?
        /// What `beneath` said as the drag entered it.
        private var entered: NSDragOperation = []

        override func hitTest(_: NSPoint) -> NSView? { nil }

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

        /// One of the operations the drag allows; none when it cannot land here.
        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            if dragged(sender) == nil, !files(sender).isEmpty { return filesUpdated(sender) }
            guard let drag = dragged(sender), onDragOver(drag, zone(of: sender)) else {
                left()
                return []
            }
            let allowed = sender.draggingSourceOperationMask
            return [NSDragOperation.copy, .move, .generic].first(where: allowed.contains) ?? .generic
        }

        private func filesUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            if onFilesOver(files(sender), zone(of: sender)) {
                hand(to: nil, sender)
                return .copy
            }
            let view = under(sender)
            guard let view else {
                hand(to: nil, sender)
                return []
            }
            guard view === beneath else {
                hand(to: view, sender)
                entered = view.draggingEntered(sender)
                return entered
            }
            // As AppKit does: a view that does not follow the drag (a terminal) keeps what it said as it entered.
            let method = { (type: AnyClass) in class_getInstanceMethod(type, #selector(NSView.draggingUpdated(_:))).map(method_getImplementation) }
            return method(type(of: view)) != method(NSView.self) ? view.draggingUpdated(sender) : entered
        }

        /// The view under the pointer that asks for what the drag carries, as AppKit would find it without this one.
        private func under(_ sender: any NSDraggingInfo) -> NSView? {
            guard let frame = window?.contentView?.superview else { return nil }
            let types = Set(sender.draggingPasteboard.types ?? [])
            var view = frame.hitTest(sender.draggingLocation)
            while let found = view, found.isHidden || Set(found.registeredDraggedTypes).isDisjoint(with: types) { view = found.superview }
            return view === self ? nil : view
        }

        /// The drag leaves the view it was handed to, if any, for `view`.
        private func hand(to view: NSView?, _ sender: (any NSDraggingInfo)?) {
            if beneath !== view { beneath?.draggingExited(sender) }
            beneath = view
        }

        private func files(_ sender: any NSDraggingInfo) -> [URL] {
            let seq = sender.draggingSequenceNumber
            if filesSequence != seq { (filesSequence, cachedFiles) = (seq, FileDrop.files(on: sender.draggingPasteboard)) }
            return cachedFiles
        }

        private func dragged(_ sender: any NSDraggingInfo) -> Dragged? {
            let seq = sender.draggingSequenceNumber
            if cachedSequence == seq { return cachedDrag }
            cachedSequence = seq
            cachedDrag = sender.draggingPasteboard.data(forType: Dragged.pasteboardType)
                .flatMap { try? JSONDecoder().decode(Dragged.self, from: $0) }
            return cachedDrag
        }

        /// Where over the pane the pointer is, each way measured against the pane's own width and height.
        private func zone(of sender: any NSDraggingInfo) -> Zone {
            let point = convert(sender.draggingLocation, from: nil)
            let x = point.x / max(bounds.width, 1), down = (isFlipped ? point.y : bounds.height - point.y) / max(bounds.height, 1)
            let side: SplitPosition = min(x, 1 - x) < min(down, 1 - down) ? (x < 0.5 ? .left : .right) : (down < 0.5 ? .top : .bottom)
            return Zone(side: side, middle: abs(x - 0.5) < 0.2 && abs(down - 0.5) < 0.2,
                        edge: min(x, 1 - x, down, 1 - down) < 1.0 / 6)
        }

        private func left() {
            _ = onDragOver(nil, nil)
            _ = onFilesOver(nil, nil)
        }
        override func draggingExited(_ sender: (any NSDraggingInfo)?) {
            left()
            hand(to: nil, sender)
        }
        override func draggingEnded(_ sender: any NSDraggingInfo) {
            // Optional for a destination, and NSView has none: sent unasked, it throws inside the drag and the drag never ends.
            if let beneath, beneath.responds(to: #selector(NSDraggingDestination.draggingEnded(_:))) { beneath.draggingEnded(sender) }
            beneath = nil
            (cachedSequence, cachedDrag, filesSequence, cachedFiles) = (nil, nil, nil, [])
            left()
        }
        override func prepareForDragOperation(_: any NSDraggingInfo) -> Bool { true }

        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            let drag = dragged(sender), files = drag == nil ? files(sender) : []
            cachedSequence = nil
            cachedDrag = nil
            left()
            if let drag { return onDrop(drag, zone(of: sender)) }
            guard !files.isEmpty else { return false }
            if onFilesOver(files, zone(of: sender)) {
                left()
                return onFilesDrop(files, zone(of: sender))
            }
            guard let view = beneath ?? under(sender) else { return false }
            let taken = view.prepareForDragOperation(sender) && view.performDragOperation(sender)
            if taken { view.concludeDragOperation(sender) }
            return taken
        }
    }
}

/// Takes files and folders from Finder (`Workspace.openDropped`) over the strip or the empty panel. An AppKit view
/// asking for files only, so the app's own drags (a file promise, never a file's URL) still reach what is under it;
/// clicks pass through.
struct FileDrop: NSViewRepresentable {
    let onOver: (Bool) -> Void
    let onDrop: ([URL]) -> Bool

    /// This Mac's files a drag carries: none for anything else.
    static func files(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    func makeNSView(context _: Context) -> Catcher {
        let view = Catcher()
        view.registerForDraggedTypes([.fileURL])
        return view
    }

    func updateNSView(_ view: Catcher, context _: Context) { (view.onOver, view.onDrop) = (onOver, onDrop) }

    final class Catcher: NSView {
        var onOver: (Bool) -> Void = { _ in }
        var onDrop: ([URL]) -> Bool = { _ in false }

        override func hitTest(_: NSPoint) -> NSView? { nil }
        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            let some = !FileDrop.files(on: sender.draggingPasteboard).isEmpty
            onOver(some)
            return some ? .copy : []
        }
        override func draggingExited(_: (any NSDraggingInfo)?) { onOver(false) }
        override func draggingEnded(_: any NSDraggingInfo) { onOver(false) }
        override func prepareForDragOperation(_: any NSDraggingInfo) -> Bool { true }
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            onOver(false)
            return onDrop(FileDrop.files(on: sender.draggingPasteboard))
        }
    }
}

/// Every host's tabs in one glass capsule, a new tab's "+" beside it, and the active session's state.
private struct BottomBar: View {
    @Environment(Workspace.self) private var workspace
    /// The row's width, which the canvas strip's room is read from.
    @ViewState private var stripRow = TabStripRow()

    var body: some View {
        let tabs = workspace.tabs
        HStack(spacing: TabStripRow.spacing) {
            // The strip on the canvas: it hugs its tabs while they fit, shortens their titles, then scrolls with fades.
            TabStripCanvas(row: stripRow)
                .padding(TabStripRow.padding)
                .frame(height: Theme.tabBar)
                .glassEffect(.regular, in: .capsule)
                .layoutPriority(1) // the bar's width is the tabs' before it is the empty end's
                // The capsule follows the tabs' width as a tab is shown, opened, closed or moved (the chips glide on the
                // canvas themselves).
                .animation(Theme.motion, value: workspace.layout.activeSplitTabId)
                .animation(Theme.motion, value: tabs.map(\.id))
            BottomBarPlusButton()
            BottomBarEndDrop()
            BottomBarStatus()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { stripRow.width = $0 }
        .padding(.horizontal, Theme.paneMargin)
        .frame(height: Theme.bottomBar)
        // Files and folders from Finder anywhere on the strip are a new tab; the end of the strip is lit for them.
        .overlay {
            FileDrop { over in
                if over, workspace.dropTarget != Workspace.stripEnd { workspace.dropTarget = Workspace.stripEnd }
                else if !over, workspace.dropTarget == Workspace.stripEnd { workspace.dropTarget = nil }
            } onDrop: { workspace.openDropped($0, .tab) }
        }
    }
}

private struct BottomBarPlusButton: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let atEnd = workspace.dropTarget == Workspace.stripEnd
        // "+" asks what to open, the host's terminal or its files. It marks the end of the strip too: a tab
        // dropped on the bar beyond it goes last, a sidebar row opens its tab.
        // the same menu as ⇧⌘+ (`askNewTab`), at the "+": the canvas draws it, its ring and its press.
        NewTabCanvas(atEnd: atEnd) { workspace.askNewTab() }
            .glassEffect(.regular, in: .circle)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { workspace.plusFrame = $0 }
    }
}

private struct BottomBarEndDrop: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Color.clear.frame(minWidth: TabStripRow.endLeast, maxWidth: .infinity).contentShape(.rect)
            .dropDestination(for: Dragged.self) { drags, _ in
                workspace.dropTarget = nil
                return drags.first.map { workspace.dropped($0, before: nil) } ?? false
            } isTargeted: { over in
                if over { workspace.dropTarget = Workspace.stripEnd }
                else if workspace.dropTarget == Workspace.stripEnd { workspace.dropTarget = nil }
            }
    }
}

private struct BottomBarStatus: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let status = workspace.activeSession.flatMap(workspace.status(of:))
        Group {
            if let status {
                StatusCanvas(status: status).transition(.opacity)
            }
        }
        .animation(Theme.motion, value: status) // Connecting… turning into Connected, or another pane's state
    }
}

extension Workspace {
    /// A host's name: its saved host's, This Mac, or the title of a session whose host was deleted since.
    func name(of key: String) -> String {
        if key == Self.thisMac { return "This Mac" }
        if let cached = hostNames[key] { return cached }
        if let host = connections.first(where: { $0.id == key }) { return host.name.flatMap { $0.isEmpty ? nil : $0 } ?? host.host }
        return tabs(of: key).first.map(title(of:)) ?? "Host"
    }

    /// The bottom bar's status: the active SSH session's real state, the multiplexer once a persistent one attached.
    func status(of session: TerminalSession) -> String? {
        guard session.args != nil else { return nil }
        if session.ended { return session.dropped ? "Disconnected" : "Ended" }
        if !session.isAttached { return session.autoReconnecting ? "Reconnecting…" : QuickConnectView.label(for: session.step) }
        return session.muxMode.map { "\($0) · attached" } ?? "Connected"
    }
}

struct WorkspaceFocusKey: FocusedValueKey {
    typealias Value = Workspace
}

extension FocusedValues {
    /// Set while the main window is key; menu commands use it to tell it from Settings.
    var workspace: Workspace? {
        get { self[WorkspaceFocusKey.self] }
        set { self[WorkspaceFocusKey.self] = newValue }
    }
}
