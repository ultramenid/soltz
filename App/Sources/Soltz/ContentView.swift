// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzFilesUI
import SoltzHostsUI
import SoltzModel
import SoltzTerminal
import SoltzWorkspace
import SwiftUI

/// The main window: the sidebar's hosts card and, beside it, the workspace of the host picked there, over the blurred
/// desktop. Every host's sessions keep running whichever is shown.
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
        .sheet(item: $workspace.newHost) { NewHostView(form: $0) }
        .sheet(item: $workspace.connectForm) { QuickConnectView(form: $0).glassSheet() }
        .sheet(item: $workspace.editing) { EditHostSheet(host: $0) }
        .sheet(item: $workspace.naming) { GroupSheet(form: $0) }
        .sheet(isPresented: $workspace.showingSettings) { SettingsSheet() }
        .sheet(isPresented: $workspace.vaultLocked) { UnlockVaultView().glassSheet() }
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
        // One conflict question for the window, whichever files pane a copy came from.
        .transferConflicts(workspace.transfers)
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
        Text("Double-click a host to connect, or drag it here").font(Theme.body).foregroundStyle(.secondary)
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

/// Edit host as a card: New host's rows for a saved host, its stored key named where a new host shows the file chosen.
private struct EditHostSheet: View {
    let host: Connection
    @Environment(Workspace.self) private var workspace
    @ViewState private var storedKey: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Edit host").font(Theme.title).padding(.horizontal, Theme.sheetInset).padding(.top, 20)
                .accessibilityAddTraits(.isHeader)
            HostEditor(connection: host, connections: workspace.connections, folders: workspace.folders,
                       identities: workspace.identities, keys: workspace.keys, compactWidth: Theme.sheetWidth,
                       storedKey: storedKey, motion: Theme.motion, actions: { problem, save in
                AnyView(SheetActions(problem: problem, action: "Save", disabled: problem != nil,
                                     cancel: { workspace.editing = nil }, run: save))
            }) { host, secrets in
                workspace.change("Couldn’t Save the Host") { try await workspace.save(host, secrets) }
            }
        }
        .glassSheet()
        .task { storedKey = await workspace.keySummary(of: host) }
    }
}

/// Settings as a card: its title in the card, as on Home, and Done.
private struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings").font(Theme.title).padding(.horizontal, Theme.sheetInset).padding(.top, 20)
                .accessibilityAddTraits(.isHeader)
            // In a window too short for every setting, they scroll between the title and Done.
            ScrollView { SettingsView() }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: (NSApp.windows.first { $0.identifier?.rawValue == "main" }?.contentLayoutRect.height ?? .infinity) - Theme.settingsChrome)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(Pill(prominent: true, height: Theme.buttonHeight, font: Theme.body.weight(.semibold)))
            }
            .padding(.horizontal, Theme.sheetInset - 6)
            .padding(.bottom, 16)
        }
        .frame(width: 420)
        .glassSheet()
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
                TransferQueueView(queue: workspace.transfers)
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
                Button { workspace.setMinimized(session.id, false) } label: {
                    Label(workspace.label(of: session), systemImage: session.symbol)
                        .lineLimit(1).frame(maxWidth: Theme.floatingCapsule).fixedSize() // as wide as its name, to a point
                }
                .buttonStyle(Pill(font: Theme.chrome))
                .help("Show \(workspace.label(of: session))")
                .transition(Theme.arrival)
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
private struct PaneCard: View {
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
                ClickObserving(content: EditorPane(session: session, page: page, buttons: AnyView(PaneButtons(session: session, floating: floating, isSplit: isSplit, narrow: narrow))),
                               unseen: hidden,
                               onClick: { workspace.activatePane(of: session.id) })
            } else if let page = session.web {
                ClickObserving(content: WebPane(session: session, page: page, buttons: AnyView(PaneButtons(session: session, floating: floating, isSplit: isSplit, narrow: narrow))),
                               unseen: hidden,
                               onClick: { workspace.activatePane(of: session.id) })
            } else if session.showsFiles {
                // In a hosting view of its own so that a click anywhere in it makes the pane active (`ClickObserving`).
                ClickObserving(content: FilesPane(session: session, buttons: AnyView(PaneButtons(session: session, floating: floating, isSplit: isSplit, narrow: narrow)))
                                   .environment(workspace).environment(\.filesStyle, .soltz),
                               unseen: hidden,
                               onClick: { workspace.activatePane(of: session.id) })
            } else {
                VStack(spacing: 0) {
                    PaneHeader(session: session, floating: floating, isSplit: isSplit, narrow: narrow, hidden: hidden)
                    SoltzTerminalView(session.terminal, unseen: hidden, animated: Theme.motion != nil) {
                        workspace.activatePane(of: session.id)
                    }
                    .overlay(alignment: .topTrailing) { if !hidden { FindBar(session: session) } }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
                // The same glass as the sidebar's hosts card, kept mounted so switching back to a tab never rebuilds
                // NSGlassEffectView synchronously on the main thread.
                .glassEffect(.regular, in: shape)
            }
        }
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
        .overlay(alignment: .bottom) { PaneStateOverlay(session: session, hidden: hidden) }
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

/// Isolated pane header so title/cwd/agent updates never re-evaluate `PaneCard`'s drop or terminal modifiers.
private struct PaneHeader: View {
    let session: TerminalSession
    let floating: Bool
    let isSplit: Bool
    let narrow: Bool
    let hidden: Bool
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let label = workspace.label(of: session)
        HStack(spacing: 6) {
            // The pane's handle: dragged onto another pane it moves there, onto the tabs it becomes a tab.
            HStack(spacing: 6) {
                ZStack {
                    if let agent = session.agent {
                        AgentMark(agent: agent, program: session.program, size: Theme.paneIcon, weight: .semibold)
                    } else {
                        Image(systemName: "chevron.right").font(.system(size: Theme.paneIcon - 2, weight: .semibold))
                            .foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                .frame(width: AgentMark.side(Theme.paneIcon), height: AgentMark.side(Theme.paneIcon))
                Text(label).font(Theme.chromeStrong).lineLimit(1)
                if let cwd = session.cwd {
                    Text(PaneCard.abbreviated(cwd)).font(Theme.chromeRegular).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                        .contentTransition(.opacity).transition(.opacity)
                }
                Spacer(minLength: 2)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .draggable(Dragged(kind: .pane, id: session.id)) { DragChip(title: label, systemImage: "terminal") }
            // A page on a port its programs listen on, a click away. Said as it is: a number in a key of words is
            // grouped as the region writes thousands, and a port read `:53.750`.
            if !narrow, !floating {
                ForEach(session.ports.prefix(2), id: \.self) { port in
                    Button { workspace.preview(port, beside: session) } label: {
                        Label { Text(verbatim: ":\(port)") } icon: { Image(systemName: "globe") }.fixedSize()
                    }
                    .buttonStyle(Pill(height: 18, font: Theme.chrome.monospacedDigit()))
                    .help(Text(verbatim: "A program in this pane serves localhost:\(port). Open it in a page beside the pane"))
                }
            }
            PaneButtons(session: session, floating: floating, isSplit: isSplit, narrow: narrow)
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(height: Theme.paneHeader)
        .clipped() // what does not fit a very narrow pane is cut, not drawn over the pane beside it
        .animation(Theme.motion, value: session.cwd)
    }
}

/// The pane's own header buttons: each acts on this pane.
private struct PaneButtons: View {
    let session: TerminalSession
    let floating: Bool
    let isSplit: Bool
    let narrow: Bool
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let maximized = workspace.layout.maximizedPaneId != nil
        HStack(spacing: 2) {
            if floating {
                button("Back Among the Panes", "pip.exit") { workspace.restore(session.id) }
                button("Minimize", "minus") { workspace.setMinimized(session.id, true) }
            } else {
                if !narrow {
                    // What the new pane is to be is asked, as "+" asks of a tab (⌘D and ⇧⌘ with an arrow ask
                    // nothing: another like this one).
                    add("New Pane at the Right", "rectangle.split.2x1", .right)
                    add("New Pane Below", "rectangle.split.1x2", .below)
                }
                button(maximized ? "Restore Pane" : "Maximize Pane",
                       maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") { workspace.toggleMaximize() }
                    .disabled(!isSplit)
                button("Float Pane", "pip.enter") { workspace.float(session.id) }
            }
            button("Close Pane", "xmark") { workspace.close(session.id) }
        }
    }

    private func add(_ title: String, _ symbol: String, _ placement: Placement) -> some View {
        Menu { NewItems(source: session, placement: placement) } label: {
            Image(systemName: symbol).font(.system(size: Theme.paneIcon)).foregroundStyle(.secondary)
                .frame(width: Theme.paneButton, height: Theme.paneButton).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(title + ": a terminal, an agent, an editor, files or a page")
        .accessibilityLabel(title)
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol) {
            workspace.activatePane(of: session.id)
            action()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(PaneButton())
        .help(title)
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

/// Isolated connecting/ended pill so `step` and `reconnectWait` updates only re-evaluate this pill.
private struct PaneStateOverlay: View {
    let session: TerminalSession
    /// Its pane is in the window unseen: the spinner would turn there for as long as a host cannot be reached.
    var hidden = false
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let visible = session.ended || !session.isAttached
        Group {
            if visible {
                HStack(spacing: 10) {
                    if session.ended {
                        // An SSH tab whose shell exited has closed; a failed or given-up one offers Reconnect.
                        let reconnectable = session.dropped && session.args != nil
                        Label(reconnectable ? "Disconnected" : "Session ended", systemImage: "stop.circle")
                        if reconnectable { Button("Reconnect") { workspace.reconnect(session) } }
                    } else {
                        // upstream's overlay while connecting, the automatic reconnect's waits included (ConnectionStatusPanel).
                        Label { Text(QuickConnectView.label(for: session.step)) } icon: { if hidden { Image(systemName: "ellipsis") } else { ProgressView().controlSize(.small) } }
                        switch session.reconnectWait {
                        case .offline?: Text("You’re offline — reconnecting when the network is back").foregroundStyle(.secondary)
                        case .slow?: Text("Host still unreachable — retrying every 30 seconds").foregroundStyle(.secondary)
                        case nil: EmptyView()
                        }
                        if session.autoReconnecting {
                            Button("Reconnect") { workspace.reconnect(session) }
                                .help("Try now; the retries start over from the shortest wait")
                        }
                        if session.args != nil { Button("Cancel") { session.connectTask?.cancel() } }
                    }
                }
                .font(Theme.chrome)
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: .capsule)
                .padding(12)
                .transition(Theme.arrival)
            }
        }
        .animation(Theme.motion, value: visible)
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

/// Hugs the tab strip to its intrinsic width when tabs fit and clamps to the available width when scrolling,
/// avoiding `ViewThatFits`'s 3x chip instantiation and cross-threshold chip teardown.
private struct ClampedStrip: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let ideal = child.sizeThatFits(.unspecified)
        let width = proposal.width.map { min($0, ideal.width) } ?? ideal.width
        return CGSize(width: width, height: proposal.height ?? ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Every host's tabs in one glass capsule, a new tab's "+" beside it, and the active session's state.
private struct BottomBar: View {
    @Environment(Workspace.self) private var workspace
    @Namespace private var selection
    /// Tabs are scrolled out of the strip at its start, at its end.
    @ViewState private var hidden = [false, false]
    @ViewState private var compactTitles = false

    var body: some View {
        let tabs = workspace.tabs
        HStack(spacing: 6) {
            // Single persistent strip: hugs its tabs when they fit, shortens titles when crowded, and scrolls with
            // edge fades without tearing down TabChips across width thresholds.
            ClampedStrip {
                ScrollViewReader { strip in
                    ScrollView(.horizontal) {
                        HStack(spacing: 2) {
                            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                                TabChip(tab: tab, number: index + 1,
                                        width: compactTitles ? Theme.tabTitleShort : Theme.tabTitle,
                                        selection: selection)
                                    .transition(Theme.arrival)
                                    .id(tab.id)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .onScrollGeometryChange(for: [Bool].self) {
                        [$0.contentOffset.x > 1, $0.contentOffset.x + $0.containerSize.width < $0.contentSize.width - 1]
                    } action: { hidden = $1 }
                    .onScrollGeometryChange(for: Bool.self) { geo in
                        guard geo.containerSize.width > 0 else { return false }
                        return geo.contentSize.width > geo.containerSize.width + 1
                    } action: { _, overflows in
                        if overflows, !compactTitles { compactTitles = true }
                        else if !overflows, compactTitles, tabs.count <= 4 { compactTitles = false }
                    }
                    // Only at an end tabs are hidden beyond: the first tab, at the start, is not faded.
                    .mask {
                        HStack(spacing: 0) {
                            LinearGradient(colors: [.black.opacity(hidden[0] ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing)
                                .frame(width: Theme.tabFade)
                            Color.black
                            LinearGradient(colors: [.black, .black.opacity(hidden[1] ? 0 : 1)], startPoint: .leading, endPoint: .trailing)
                                .frame(width: Theme.tabFade)
                        }
                    }
                    // The tab shown stays in view: a new one, or one picked in the sidebar.
                    .onChange(of: workspace.layout.activeSplitTabId, initial: true) { _, tab in
                        withAnimation(Theme.motion) { strip.scrollTo(tab) }
                    }
                }
            }
            .padding(3)
            .frame(height: Theme.tabBar)
            .glassEffect(.regular, in: .capsule)
            .layoutPriority(1) // the bar's width is the tabs' before it is the empty end's
            .animation(Theme.motion, value: hidden)
            // The selection glides to the tab shown; tabs make room for a new one, close the gap of a closed one
            // and change places with a dragged one.
            .animation(Theme.motion, value: workspace.layout.activeSplitTabId)
            .animation(Theme.motion, value: tabs.map(\.id))
            BottomBarPlusButton()
            BottomBarEndDrop()
            BottomBarStatus()
        }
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
        Menu {
            NewItems(source: workspace.activeSession)
        } label: {
            Image(systemName: "plus").font(Theme.chromeStrong).frame(width: Theme.tabBar, height: Theme.tabBar)
                .contentShape(.circle).glassEffect(.regular.interactive(), in: .circle)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { workspace.plusFrame = $0 }
        .help("New tab where the pane on screen is: a terminal, an agent, an editor, files or a page (⇧⌘+)")
        .accessibilityLabel("New Tab")
        .overlay { if atEnd { Circle().strokeBorder(.tint, lineWidth: 2).allowsHitTesting(false).transition(.opacity) } }
        .animation(Theme.motion, value: atEnd)
    }
}

private struct BottomBarEndDrop: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Color.clear.frame(minWidth: 12, maxWidth: .infinity).contentShape(.rect)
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
                Text(status).font(Theme.chromeRegular).foregroundStyle(.secondary).lineLimit(1)
                    .contentTransition(.opacity).transition(.opacity)
            }
        }
        .animation(Theme.motion, value: status) // Connecting… turning into Connected, or another pane's state
    }
}

/// A tab of the strip: click to show, pin and close from the context menu, drag to another place in the strip. The
/// shown tab has the selection pill the sidebar's rows have; a dot tells a live tab from an ended one, and turns into
/// Close under the pointer; a files tab has a folder before its name.
private struct TabChip: View {
    let tab: SplitTab
    let number: Int
    /// Its title, at most.
    let width: CGFloat
    let selection: Namespace.ID
    @Environment(Workspace.self) private var workspace
    @ViewState private var hovering = false
    @ViewState private var springLoadTask: Task<Void, Never>?

    var body: some View {
        let isActive = workspace.layout.activeSplitTabId == tab.id
        let isPinned = workspace.isPinned(tab)
        let ended = workspace.hasEnded(tab)
        let session = tab.root.findLeaf(tab.activePaneId).flatMap { workspace.sessions[$0.sessionId] }
        let files = session?.showsFiles == true
        let agent = workspace.agent(in: tab.root.sessionIds)
        let host = workspace.name(of: workspace.key(of: tab))
        // A folder's name says little without its host's: the strip holds every host's tabs. This Mac's need none.
        let folder = files || session.map { $0.args != nil && $0.name == nil && $0.titleFolder != nil } == true
        let title = folder && tab.name == nil ? "\(host) · \(workspace.title(of: tab))" : workspace.title(of: tab)
        let key = Workspace.key(tab.id)
        HStack(spacing: 5) {
            // One slot for the state and Close, so the tab keeps its width under the pointer.
            ZStack {
                if hovering && !isPinned {
                    Button("Close Tab", systemImage: "xmark") { workspace.closeTab(tab.id) }
                        .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 8, weight: .bold))
                        .transition(Theme.arrival)
                } else if isPinned {
                    Image(systemName: "pin.fill").font(.system(size: 8)).transition(Theme.arrival)
                } else if let agent, !ended {
                    AgentMark(agent: agent, program: workspace.program(in: tab.root.sessionIds), size: 9, weight: .semibold).transition(Theme.arrival)
                } else {
                    Circle().fill(ended ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.green)).frame(width: 6, height: 6)
                        .transition(Theme.arrival)
                }
            }
            .frame(width: AgentMark.side(9), height: AgentMark.side(9))
            .animation(Theme.motion, value: isPinned)
            .animation(Theme.motion, value: ended)
            .animation(Theme.motion, value: agent)
            if let session, files || session.web != nil || session.editor != nil { Image(systemName: session.symbol).font(.system(size: 9)).accessibilityHidden(true) }
            Text(title).lineLimit(1).frame(maxWidth: isActive ? Theme.tabTitle : width).fixedSize() // the tab shown reads in full
        }
        .font(isActive ? Theme.chromeStrong : Theme.chrome)
        .foregroundStyle(isActive && !ended ? .primary : .secondary)
        // Its weight and colour change at once. Animated, the text was drawn again on the CPU for every frame of
        // the change, and each drawing waited on the window server.
        .animation(nil, value: isActive)
        .padding(.leading, 7)
        .padding(.trailing, 11)
        .frame(minWidth: min(64, width), minHeight: Theme.tabPill, maxHeight: Theme.tabPill)
        .background {
            if isActive {
                Capsule().fill(Color(nsColor: .controlColor)).matchedGeometryEffect(id: "selection", in: selection)
            } else if hovering {
                Capsule().fill(.fill.quaternary).transition(.opacity)
            }
        }
        .contentShape(.capsule)
        .onTapGesture { workspace.activate(tab.id) }
        .onHover { hovering = $0 }
        .animation(Theme.motion, value: hovering) // the pointer's pill, and the dot turning into Close
        .contextMenu {
            if session?.args != nil, !files { Button("Open Its Files") { workspace.showFiles(for: session) } }
            Button(isPinned ? "Unpin Tab" : "Pin Tab") { workspace.togglePin(tab.id) }
            Button("Close Tab") { workspace.closeTab(tab.id) }
        }
        .draggable(Dragged(kind: .tab, id: tab.id)) { DragChip(title: title, systemImage: session?.symbol ?? "terminal") }
        // A tab dropped here takes this place, before this one; a sidebar row opens its tab.
        .dropDestination(for: Dragged.self) { drags, _ in
            springLoadTask?.cancel()
            workspace.dropTarget = nil
            let taken = drags.first.map { workspace.dropped($0, before: tab.id) } ?? false
            Workspace.drags.notice("a \(drags.first?.kind.rawValue ?? "nothing", privacy: .public) dropped on a tab: \(taken ? "taken" : "refused", privacy: .public)")
            return taken
        } isTargeted: { over in
            springLoadTask?.cancel()
            guard over else {
                if workspace.dropTarget == key { workspace.dropTarget = nil }
                return
            }
            workspace.dropTarget = key
            // Held over a tab, a drag brings it on screen: the drop can go on to one of its panes.
            springLoadTask = Task {
                try? await Task.sleep(for: .milliseconds(Theme.springLoad))
                guard !Task.isCancelled else { return }
                if workspace.dropTarget == key, workspace.layout.activeSplitTabId != tab.id { workspace.activate(tab.id) }
            }
        }
        // Where the dragged tab would go: before this one.
        .overlay(alignment: .leading) { TabDropIndicator(key: key) }
        .help(ended ? "\(host) — \(title) — ended" : "\(host) — \(title)")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tab \(number), \(title)\(ended ? ", ended" : agent.map { ", agent \($0.rawValue)" } ?? "")")
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { workspace.activate(tab.id) }
        .accessibilityAction(named: "Close Tab") { workspace.closeTab(tab.id) }
    }
}

private struct TabDropIndicator: View {
    let key: String
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let targeted = workspace.dropTarget == key
        Group {
            if targeted {
                Capsule().fill(.tint).frame(width: 3, height: Theme.tabPill - 2).offset(x: -3).transition(.opacity)
            }
        }
        .animation(Theme.motion, value: targeted)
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
