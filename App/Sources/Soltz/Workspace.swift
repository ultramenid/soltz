// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CodeEditTextView
import Network
import Observation
import os
import SoltzCore
import SoltzFilesUI
import SoltzModel
import SoltzTerminal
import SoltzWorkspace
import SwiftUI
import UniformTypeIdentifiers

/// What is dragged inside the window: a sidebar host or session, or a tab. A type of its own, never text: a terminal
/// takes dropped text as a paste, and would type the id into its shell.
struct Dragged: Codable, Transferable {
    /// A host or a session from the sidebar, a tab from the strip, a pane by its header (its session's id).
    enum Kind: String, Codable { case host, session, tab, pane }

    let kind: Kind
    let id: String

    static let pasteboardType = NSPasteboard.PasteboardType("app.soltz.drag")
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: pasteboardType.rawValue))
    }
}

/// Where a new session goes: its own tab, or a new pane on one side of the active one.
enum Placement: Equatable {
    case tab, beside(SplitPosition)
    static let right = beside(.right), below = beside(.bottom)
}

/// The main window's state: open sessions, their tabs and panes, and the saved hosts (Storage.swift).
///
/// Every session lives in a `LayoutStore` split tab, one leaf or more; a tab's strip key is `split:<id>`.
/// The tabs of every host share the one strip under the panes; a tab is on its sessions' saved host, or on This Mac
/// (`thisMac`). A session shows its terminal, or its host's files (`TerminalSession.showsFiles`).
@MainActor @Observable
final class Workspace {
    static let thisMac = "this-mac"
    /// `dropTarget` over a pane of the main panel (its session follows), and over the end of the tab strip.
    static let panel = "panel:", stripEnd = "strip-end"
    let core: Core
    let layout = LayoutStore()
    private(set) var sessions: [String: TerminalSession] = [:]
    /// Sessions floated out of their tabs: each is in a small card over the main panel, whatever tab is on screen,
    /// and goes on running.
    private(set) var floating: [String] = []
    /// The floating ones minimized: each is a capsule in the corner until it is clicked.
    private(set) var minimized: Set<String> = []
    /// The host of the tab on screen, a saved host's id or `thisMac`; nil shows none.
    private(set) var shown: String?
    /// Each host's tab shown last, to come back to from another host's.
    @ObservationIgnored private var lastTab: [String: String] = [:]
    var showingSettings = false
    /// What a dragged host, session or tab is over: a sidebar group's id ("" for no group), a tab's key, or the
    /// pane (`panel`, then the pane's session).
    var dropTarget: String?
    /// Over a pane: the side of it the new pane would take; none is the whole of it, to change places with.
    var dropSide: SplitPosition?
    /// The size the panes of a tab share on screen, for `place` to tell whether one more has room; zero until laid out.
    @ObservationIgnored var paneArea = CGSize.zero
    /// Where the strip's "+" is in the window, top left first, for its menu opened from the keyboard (`askNewTab`).
    @ObservationIgnored var plusFrame = CGRect.zero
    /// What the app's own drags did, for when one does nothing: kinds and outcomes, no names
    /// (`log show --predicate 'subsystem == "app.soltz"'`).
    static let drags = Logger(subsystem: "app.soltz", category: "drag")
    var newHost: NewHostForm?
    /// The session whose sidebar row is a field while it is named (`rename`).
    var renaming: String?
    /// The group being named in its card.
    var naming: GroupNaming?
    /// The saved host open in the full editor.
    var editing: Connection?
    /// A saved host's login prompt (it had none stored).
    var connectForm: ConnectForm?
    var failure: Failure?
    let updates = Updates()
    /// What "Check for Updates…" found.
    var updateNotice: UpdateNotice?
    /// A master-password vault waiting for its password; the unlock sheet shows meanwhile.
    var vaultLocked = false
    var font = TerminalFont() {
        didSet {
            if font != oldValue {
                SoltzTerminalModel.setSharedFont(
                    family: font.family.isEmpty ? nil : font.family,
                    size: font.size,
                    lineHeight: font.lineHeight
                )
                for session in sessions.values { session.editor?.font = font } // the editors read as the terminals do
            }
        }
    }
    private(set) var connections: [Connection] = []
    /// O(1) lookup of saved host display names, refreshed on `reload()`.
    @ObservationIgnored var hostNames: [String: String] = [:]
    /// What each host last said is live on it, by `liveKey` (`refreshLive`): every persistent session there.
    var live: [String: [LiveSession]] = [:]
    @ObservationIgnored var liveRefreshInFlight: Set<String> = []
    @ObservationIgnored var lastLiveRefresh: [String: ContinuousClock.Instant] = [:]
    private(set) var folders: [Folder] = []
    private(set) var identities: [Identity] = []
    private(set) var keys: [SshKey] = []
    /// Every copy between panes, app-wide, as upstream's `transferQueueStore`.
    let transfers = TransferQueue()
    let localFiles = LocalFileProvider()
    /// SSH sessions' files by `TerminalSession.id`, opened when first shown and closed with their session.
    @ObservationIgnored var fileProviders: [String: SftpFileProvider] = [:]
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var scrollMonitor: Any?
    /// The sidebar is off the window's edge and the panes have its place (`setSidebar`): from the View menu, or two
    /// fingers swept sideways where it stands.
    var sidebarHidden = false
    /// How far the fingers have gone in the sweep under way; nil when it did not begin where the sidebar stands.
    @ObservationIgnored private var swept: CGVector?
    @ObservationIgnored var notificationObservers: [NSObjectProtocol] = []
    /// Whether the system has a usable network path; nil until it first says (Reconnect.swift).
    @ObservationIgnored var networkUp: Bool?
    @ObservationIgnored var pathMonitor: NWPathMonitor?
    @ObservationIgnored var lastWakeAll: ContinuousClock.Instant?
    /// Where the tabs are written down for the next launch; nil keeps none (tests).
    @ObservationIgnored private let savedURL: URL?
    /// Last bytes written to `workspace.json`, so resign-active skips disk writes when nothing changed.
    @ObservationIgnored private var lastSavedWorkspaceData: Data?
    /// The launch has reopened what was written down, so it may be written over.
    @ObservationIgnored private var reopened = false
    /// Where a notice of an agent goes, by its session (Notices.swift): the system, in the app people run; nowhere
    /// in a test run. And how long an agent has stopped before it is one.
    @ObservationIgnored var notify: ((String, Notice) -> Void)?
    @ObservationIgnored var noticeTaps: AnyObject?
    @ObservationIgnored var noticeSettle = Duration.seconds(2)
    /// The panes the user was told of and has not come to since: the sidebar's Needs You (`needing`), and how many
    /// is the number on the Dock icon.
    var noticed: Set<String> = [] {
        didSet {
            NSApp?.dockTile.badgeLabel = noticed.isEmpty ? nil : "\(noticed.count)"
            if told.keys.contains(where: { !noticed.contains($0) }) { told = told.filter { noticed.contains($0.key) } }
        }
    }
    /// The git repositories the panes are in, and those kept by hand, by `Project.id` (Projects.swift).
    var projects: [String: Project] = Dictionary(
        (UserDefaults.standard.stringArray(forKey: "pinnedProjects") ?? []).compactMap { id in
            let parts = id.split(separator: "\0", maxSplits: 1).map(String.init)
            return parts.count == 2 ? (id, Project(host: parts[0], root: parts[1])) : nil
        }, uniquingKeysWith: { first, _ in first })
    /// The projects kept in the sidebar with no tab in them, by id: this Mac's own list, as its closed rows are.
    var pinned: [String] = UserDefaults.standard.stringArray(forKey: "pinnedProjects") ?? [] {
        didSet { UserDefaults.standard.set(pinned, forKey: "pinnedProjects") }
    }
    /// What each of them was told for, and since when.
    private(set) var told: [String: (said: String, since: Date)] = [:]

    /// The panes whose agents need the user, for the sidebar's list and its key: one asking before one that
    /// stopped, the one waiting longest first. Every ADE's users ask which agent needs them, and to be taken there.
    var needing: [TerminalSession] {
        noticed.compactMap { sessions[$0] }.sorted {
            let (first, second) = ($0.agent == .asking ? 0 : 1, $1.agent == .asking ? 0 : 1)
            return first != second ? first < second : (told[$0.id]?.since ?? .distantPast) < (told[$1.id]?.since ?? .distantPast)
        }
    }

    /// Window › Show Next Agent: the pane that needs the user most.
    func showNeeding() {
        guard let next = needing.first else { return }
        noticed.remove(next.id) // come to, whether or not the app is in front
        reveal(next.id)
    }

    /// `session` is among those that need the user, for what it `said`; one already there keeps its place.
    func tell(of session: TerminalSession, _ said: String) {
        noticed.insert(session.id)
        told[session.id] = (said, told[session.id]?.since ?? .now)
    }
    /// Where agents reach the connected hosts while Settings lets them (Agents.swift), and what listens there.
    let agentSocket: URL?
    @ObservationIgnored let agentServer = LineServer()
    /// Where terminal-browser in a local shell opens and drives panes while Settings lets it (PaneControl.swift).
    let paneSocket: URL?
    @ObservationIgnored let paneServer = LineServer()
    /// Settings' "Let Programs Open Panes": the socket answers either way, with the methods only while it is on.
    @ObservationIgnored var panesAllowed = false
    /// The agents on this Mac whose settings have Soltz's server (`AgentSetup`), as Settings shows them.
    var agentsSetUp: [AgentSetup.Agent] = []

    /// A core keeping hosts, known hosts and the vault in `dataDir`, the vault's key in `keychain`.
    /// Without `dataDir` it runs sessions only and every storage call fails (tests).
    init(dataDir: URL? = nil, keychain: Keychain = .memory) {
        savedURL = dataDir?.appending(path: "workspace.json")
        agentSocket = dataDir?.appending(path: "mcp.sock")
        paneSocket = dataDir?.appending(path: "terminal-browser.sock")
        if let paneSocket { Self.takeTerminalEnvironment(socket: paneSocket) }
        do {
            core = try dataDir.map { try Core.withDataDir(dataDir: $0.path(percentEncoded: false), keychain: keychain) } ?? Core()
        } catch {
            core = Core()
            failure = Failure(title: "Couldn’t Open Soltz’s Data", message: describe(error))
        }
    }

    isolated deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        pathMonitor?.cancel()
        for observer in notificationObservers { NotificationCenter.default.removeObserver(observer) }
    }

    static func key(_ tabId: String) -> String { "split:\(tabId)" }

    var activeSession: TerminalSession? {
        layout.root?.findLeaf(layout.activePaneId).flatMap { sessions[$0.sessionId] }
    }

    /// The active session while a tab is on screen.
    var shownSession: TerminalSession? { shown != nil ? activeSession : nil }

    // MARK: - Hosts

    /// The host a session is on: its saved host's id, else This Mac.
    func key(ofSession id: String) -> String { sessions[id]?.hostID ?? Self.thisMac }

    /// The host `tab` is on: its sessions' saved host, else This Mac.
    func key(of tab: SplitTab) -> String {
        tab.root.sessionIds.lazy.compactMap { self.sessions[$0]?.hostID }.first ?? Self.thisMac
    }

    /// A host's tabs, in strip order.
    /// A tab is every host's that has a pane in it.
    func tabs(of key: String) -> [SplitTab] { tabs.filter { $0.root.sessionIds.contains { self.key(ofSession: $0) == key } } }

    /// A host's sessions, in tab then pane order, then the floating ones: what the sidebar lists under it.
    func sessions(of key: String) -> [TerminalSession] {
        (tabs.flatMap(\.root.sessionIds) + floating).compactMap { sessions[$0] }.filter { self.key(ofSession: $0.id) == key }
    }

    /// What the sidebar lists under a host: one row a tab, with the host's panes in it together, then each floating
    /// one by itself.
    func sessionRows(of key: String) -> [[TerminalSession]] {
        let mine = { (ids: [String]) in ids.compactMap { self.sessions[$0] }.filter { self.key(ofSession: $0.id) == key } }
        return tabs.map { mine($0.root.sessionIds) }.filter { !$0.isEmpty } + mine(floating).map { [$0] }
    }

    /// Shows a host's tab, the one it showed last; nil, or a host without tabs, shows none. Sessions keep running
    /// either way.
    func show(_ key: String?) {
        let mine = key.map(tabs(of:)) ?? []
        guard let key, let tab = mine.first(where: { $0.id == lastTab[key] }) ?? mine.first else {
            shown = nil
            return
        }
        layout.activateSplitTab(tab.id)
        follow()
        focusActive()
    }

    /// The tab now on screen says which host is shown, and is the one that host comes back to; with no tab, none is.
    func follow() {
        let tab = layout.splitTabs.first { $0.id == layout.activeSplitTabId }
        shown = tab.map(key(of:))
        if let tab, let shown { lastTab[shown] = tab.id }
    }

    /// Shows a session picked in the sidebar: its tab and its pane. A floating one comes back among the panes, a
    /// minimized one to its card.
    func reveal(_ sessionId: String) {
        if minimized.contains(sessionId) { return setMinimized(sessionId, false) }
        if floating.contains(sessionId) { return restore(sessionId) }
        guard let tab = layout.splitTabs.first(where: { $0.root.sessionIds.contains(sessionId) }),
              let leaf = tab.root.findLeaf(session: sessionId) else { return }
        layout.activateSplitTab(tab.id)
        layout.setActivePane(leaf.id)
        if let maximized = layout.maximizedPaneId, maximized != leaf.id { layout.setMaximized(nil) } // it would be behind it
        follow()
        focusActive()
    }

    /// Dropped on the tabs, or on the panel while it is empty. A sidebar row is new work on that host, in a new tab;
    /// a pane, open already, becomes a tab of its own.
    @discardableResult
    func openTab(for drag: Dragged) -> Bool {
        guard drag.kind == .pane else { return start(drag, .tab) }
        guard lift(drag.id) else { return false }
        place(drag.id, .tab)
        focusActive()
        return true
    }

    /// Whether a drop on the pane showing `sessionId` does anything: not the tab on screen's, which is there already,
    /// nor a pane's on itself.
    func lands(_ drag: Dragged, on sessionId: String) -> Bool {
        switch drag.kind {
        case .host, .session: true
        case .tab: drag.id != layout.activeSplitTabId && layout.splitTabs.contains { $0.id == drag.id }
        case .pane: drag.id != sessionId && (floating.contains(drag.id) || layout.splitTabs.contains { $0.root.sessionIds.contains(drag.id) })
        }
    }

    /// Dropped on a pane, on the side of it the drop was nearest. A sidebar row is the same new work as on the tabs,
    /// in a new pane there. What is open already moves there: a pane dragged by its header, and a tab from the
    /// strip, whose panes move in, each beside the last, as it leaves the strip. So a tab can have panes of several
    /// hosts.
    @discardableResult
    func openPane(for drag: Dragged, beside sessionId: String, _ side: SplitPosition) -> Bool {
        guard layout.root?.findLeaf(session: sessionId) != nil, lands(drag, on: sessionId) else { return false }
        let moving: [String]
        switch drag.kind {
        case .host, .session:
            activatePane(of: sessionId)
            return start(drag, .beside(side))
        case .pane:
            guard lift(drag.id) else { return false }
            moving = [drag.id]
        case .tab:
            moving = layout.splitTabs.first { $0.id == drag.id }?.root.sessionIds ?? []
            layout.closeSplitTab(drag.id)
        }
        activatePane(of: sessionId)
        for id in moving { place(id, .beside(side)) }
        focusActive()
        return true
    }

    /// A pane dropped on the middle of another: the two change places. A floating one takes the pane's place, and
    /// that pane floats in its stead.
    @discardableResult
    func swap(_ drag: Dragged, with sessionId: String) -> Bool {
        guard drag.kind == .pane, lands(drag, on: sessionId), let target = layout.root?.findLeaf(session: sessionId),
              layout.swapSession(in: target.id, with: drag.id) != nil else { return false }
        if let index = floating.firstIndex(of: drag.id) { floating[index] = sessionId }
        focusActive()
        return true
    }

    /// A session's drop opens another like it (the same host and directory, terminal or files); a host's is its Open.
    private func start(_ drag: Dragged, _ placement: Placement) -> Bool {
        switch drag.kind {
        case .session:
            guard let session = sessions[drag.id] else { return false }
            duplicate(session, placement)
        case .host:
            if drag.id == Self.thisMac { newLocalTerminal(placement) }
            else if let host = connections.first(where: { $0.id == drag.id }) { connect(to: host, placement) }
            else if let left = sessions(of: drag.id).first { duplicate(left, placement) } // its host was deleted since
            else { return false }
        case .tab, .pane: return false
        }
        return true
    }

    /// After a tab closed: the tab now on screen is followed, unless none was shown.
    private func settle() {
        if shown != nil { follow() }
    }

    // MARK: - Tabs

    /// Strip order: pinned tabs first, then the user's order (`titlebarOrder`).
    var tabs: [SplitTab] {
        var byKey: [String: SplitTab] = Dictionary(minimumCapacity: layout.splitTabs.count)
        var keys: [String] = []
        keys.reserveCapacity(layout.splitTabs.count)
        for tab in layout.splitTabs {
            let key = Self.key(tab.id)
            byKey[key] = tab
            keys.append(key)
        }
        let ordered = mergeTitlebarItems(layout.titlebarOrder, keys).compactMap { byKey[$0] }
        guard !layout.pinnedKeys.isEmpty else { return ordered }
        let pinned = Set(layout.pinnedKeys)
        return ordered.filter { pinned.contains(Self.key($0.id)) } + ordered.filter { !pinned.contains(Self.key($0.id)) }
    }

    func isPinned(_ tab: SplitTab) -> Bool { layout.pinnedKeys.contains(Self.key(tab.id)) }

    func title(of tab: SplitTab) -> String {
        tab.name ?? tab.root.findLeaf(tab.activePaneId).flatMap { sessions[$0.sessionId] }.map(label(of:)) ?? "Terminal"
    }

    /// What a session is called in the sidebar, on its tab and on its pane: the name it was given, else a terminal's
    /// title, a files pane's folder. A shell's own title, `user@host:~/a/b`, is called by its folder: the rest is the
    /// same on every tab, and what is cut off first is the folder.
    func label(of session: TerminalSession) -> String {
        if let name = session.name { return name }
        guard session.showsFiles else { return session.titleFolder ?? session.title }
        return session.filesPath.isEmpty ? "Files" : session.filesPath.split(separator: "/").last.map(String.init) ?? "/"
    }

    /// The agent among these sessions' to show for them all: one asking before one at work, before one waiting.
    func agent(in ids: [String]) -> TerminalSession.Agent? {
        let agents = ids.compactMap { sessions[$0]?.agent }
        return [.asking, .working].first(where: agents.contains) ?? agents.first
    }

    /// Which agent that one is (`TerminalSession.program`).
    func program(in ids: [String]) -> String? {
        let shown = agent(in: ids)
        return ids.lazy.compactMap { self.sessions[$0] }.first { $0.agent == shown }?.program
    }

    /// Names a session, on this Mac only; a blank name gives it back the one it had by itself.
    func rename(_ sessionId: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        sessions[sessionId]?.name = name.isEmpty ? nil : name
    }

    func hasEnded(_ tab: SplitTab) -> Bool {
        tab.root.sessionIds.allSatisfy { sessions[$0]?.ended ?? true }
    }

    func activate(_ tabId: String) {
        layout.activateSplitTab(tabId)
        follow()
        focusActive()
    }

    /// The next or previous tab of the strip.
    func selectTab(offset: Int) {
        guard !tabs.isEmpty else { return }
        let index = tabs.firstIndex { $0.id == layout.activeSplitTabId } ?? 0
        activate(tabs[((index + offset) % tabs.count + tabs.count) % tabs.count].id)
    }

    /// ⌘1 to ⌘8: that tab of the strip, if there is one; ⌘9: the last, as in Safari and Terminal.
    func selectTab(number: Int) {
        let strip = tabs
        let index = number == 9 ? strip.count - 1 : number - 1
        guard strip.indices.contains(index) else { return }
        activate(strip[index].id)
    }

    func togglePin(_ tabId: String) {
        let key = Self.key(tabId)
        layout.setPinned(key, !layout.pinnedKeys.contains(key))
    }

    /// A drag dropped on the tab strip, on the tab `tabId` or at its end: a tab moves there (before that tab, or
    /// last), a sidebar row opens its tab.
    func dropped(_ drag: Dragged, before tabId: String?) -> Bool {
        guard drag.kind == .tab else { return openTab(for: drag) }
        guard layout.splitTabs.contains(where: { $0.id == drag.id }) else { return false }
        layout.syncTitlebarOrder(tabs.map { Self.key($0.id) }) // every tab has its place in the order before one moves
        layout.reorderTitlebarItem([Self.key(drag.id)], tabId.map(Self.key), .before)
        return true
    }

    /// `ending` false leaves its sessions open: they are on their way somewhere else (`lift`).
    func closeTab(_ tabId: String, ending: Bool = true) {
        guard let tab = layout.splitTabs.first(where: { $0.id == tabId }), !ending || letsUnsavedGo(tab.root.sessionIds) else { return }
        // The tab beside it in the strip takes its place on screen: the next one, else the one before.
        let strip = tabs
        let beside = layout.activeSplitTabId != tabId ? nil : strip.firstIndex { $0.id == tabId }.flatMap { index in
            (strip.dropFirst(index + 1).first ?? strip.prefix(index).last)?.id
        }
        layout.closeSplitTab(tabId)
        if ending { tab.root.sessionIds.forEach(end) }
        if let beside { layout.activateSplitTab(beside) }
        settle()
        if beside != nil { focusActive() }
    }

    func closeAll() {
        layout.splitTabs.map(\.id).forEach { closeTab($0) }
        floating.forEach(close)
    }

    // MARK: - Panes

    func closePane() {
        if let id = layout.root?.findLeaf(layout.activePaneId)?.sessionId { close(id) }
    }

    /// Takes the active pane out of its tab, which has others, and returns its session, still open.
    @discardableResult
    private func detachActivePane() -> String? {
        guard let pane = layout.activePaneId else { return nil }
        return layout.detachPane(pane, keepSingleLeaf: true)
    }

    /// Closes the pane showing `sessionId`, floating or in whichever tab; the tab and the pane shown before stay shown.
    func close(_ sessionId: String) {
        guard letsUnsavedGo([sessionId]), lift(sessionId) else { return }
        end(sessionId)
        focusActive()
    }

    /// Takes `sessionId` out of where it shows, still open: from the floating ones, or out of its tab, which closes
    /// if it was alone in it. The tab shown before stays shown, and the pane that had the keys keeps them.
    private func lift(_ sessionId: String) -> Bool {
        if let index = floating.firstIndex(of: sessionId) {
            floating.remove(at: index)
            minimized.remove(sessionId)
            return true
        }
        guard let tab = layout.splitTabs.first(where: { $0.root.sessionIds.contains(sessionId) }),
              let leaf = tab.root.findLeaf(session: sessionId) else { return false }
        guard tab.root.leaves.count > 1 else {
            closeTab(tab.id, ending: false)
            return true
        }
        let before = layout.activeSplitTabId, active = layout.activePaneId
        layout.activateSplitTab(tab.id)
        layout.setActivePane(leaf.id)
        detachActivePane()
        if let before, before != tab.id, layout.splitTabs.contains(where: { $0.id == before }) { layout.activateSplitTab(before) }
        if let active, active != leaf.id, layout.root?.findLeaf(active) != nil { layout.setActivePane(active) }
        settle()
        return true
    }

    /// Floats a pane: out of its tab, into a small card over the main panel.
    func float(_ sessionId: String) {
        guard !floating.contains(sessionId), lift(sessionId) else { return }
        floating.append(sessionId)
        focusActive()
    }

    /// A floating pane's card shrinks to a capsule in the corner, or comes back from it.
    func setMinimized(_ sessionId: String, _ on: Bool) {
        if on, floating.contains(sessionId) { minimized.insert(sessionId) } else { minimized.remove(sessionId) }
        if on { focusActive() } else { sessions[sessionId]?.terminal.focus() }
    }

    /// A floating pane back among the panes: beside the active one of the tab on screen, or in a tab of its own.
    func restore(_ sessionId: String) {
        guard floating.contains(sessionId), lift(sessionId) else { return }
        place(sessionId, shown == nil ? .tab : .right)
        focusActive()
    }

    func toggleMaximize() {
        layout.setMaximized(layout.maximizedPaneId == nil ? layout.activePaneId : nil)
    }

    /// A click in a pane makes it active; the click itself focuses its terminal.
    func activatePane(of sessionId: String) {
        guard let leaf = layout.root?.findLeaf(session: sessionId), leaf.id != layout.activePaneId else { return }
        layout.setActivePane(leaf.id)
        sessions[sessionId].map { refreshProject(of: $0) }
    }

    func focusActive() {
        activeSession.map { refreshProject(of: $0) }
        // A files pane's or an editor's shell is unseen: the keys go to what the pane shows.
        if let page = activeSession?.web { page.focus() } else if let editor = activeSession?.editor { editor.focus() } else { activeSession?.terminal.focus() }
    }

    // MARK: - Sessions

    /// A shell on this Mac, in `folder` (the pane's it was opened from) or, without one, at home; `command` is typed
    /// into it (`PaneControl`).
    @discardableResult
    func newLocalTerminal(_ placement: Placement = .tab, in folder: String? = nil, typing command: String? = nil) -> TerminalSession {
        let session = TerminalSession(title: "Local", font: font)
        add(session, placement, in: folder)
        openLocal(session, in: folder, typing: command)
        return session
    }

    /// `command` is typed into the new shell: what brings an agent back (`reopen`).
    private func openLocal(_ session: TerminalSession, in folder: String? = nil, typing command: String? = nil) {
        session.terminal.allowSharedMemoryImages()
        Task {
            do {
                session.attach(try await core.openLocalShell(sink: session.sink, cols: 80, rows: 24, cwd: folder))
                if let command { session.send(Data("\(command)\n".utf8)) }
            } catch {
                session.end()
                failure = Failure(title: "Couldn’t Open a Terminal", message: describe(error))
            }
        }
    }

    /// Shows an opened (or opening) session and routes its keystrokes.
    /// `folder` is where it opens: it is in the project known there at once (`knownProject`), not listed at the end of
    /// its host's rows until git has answered and then moved into its project's.
    func add(_ session: TerminalSession, _ placement: Placement = .tab, in folder: String? = nil) {
        register(session)
        if session.project == nil, session.web == nil, let folder = session.editor?.root ?? folder, !folder.isEmpty {
            session.project = knownProject(folder, on: key(ofSession: session.id))
        }
        place(session.id, placement)
        focusActive()
    }

    /// Takes a session in and routes its keystrokes; the layout has, or is about to get, a pane for it.
    private func register(_ session: TerminalSession) {
        sessions[session.id] = session
        session.onClosed = { [weak self, weak session] cleanExit in
            if let self, let session { sessionClosed(session, cleanExit: cleanExit) }
        }
        watchAgent(of: session)
        Task { [weak self] in
            for await data in session.input { self?.route(data, from: session.id) }
        }
    }

    // MARK: - Reopening at launch

    /// The tabs and panes as they are, for the next launch. A Quick Connect session is left out: its login is in
    /// no vault, so nothing could open it again.
    var saved: SavedWorkspace {
        SavedWorkspace(layout: layout.snapshotLayout, floating: floating,
                       panes: sessions.filter { $0.value.args == nil || $0.value.hostID != nil }.mapValues { session in
                           let front = session.front
                           return .init(hostID: session.hostID, coreID: session.args?["persist"] == true ? session.coreID : nil,
                                        title: session.title, name: session.name, files: session.showsFiles,
                                        path: session.editor?.root ?? (session.args == nil ? front?.folder ?? session.cwd ?? "" : session.filesPath),
                                        program: front?.agent, conversation: front?.conversation,
                                        unasked: front?.unasked == true ? true : nil,
                                        web: session.web.map { $0.url?.absoluteString ?? "" },
                                        editor: session.editor != nil ? true : nil,
                                        opened: session.editor.flatMap { $0.tabs.isEmpty ? nil : $0.tabs.filter { $0.hasPrefix("/") } }, // not a text with no file yet
                                        shown: session.editor?.current)
                       })
    }

    /// Written synchronously when the app quits (`startNetworkWatch`), once the launch has reopened the last.
    // shortcut: not on every change, so after a crash the tabs are those of when the app was last left; a session
    // missed that way is still listed as live under its host. Write on every change if that bites.
    func saveWorkspace() {
        guard reopened, let savedURL, let data = try? JSONEncoder().encode(saved),
              data != lastSavedWorkspaceData else { return }
        lastSavedWorkspaceData = data
        try? data.write(to: savedURL, options: .atomic)
    }

    /// Background workspace snapshot on app resign: keeps `Front(pid:)` syscalls, JSON encoding, and atomic disk
    /// writes off the main thread so Cmd+Tab never stutters.
    func saveWorkspaceAsync() {
        guard reopened, let savedURL else { return }
        let snapshotLayout = layout.snapshotLayout
        let floatingSnapshot = floating
        let previous = lastSavedWorkspaceData
        struct Capture: Sendable {
            let id: String
            let hostID: String?
            let coreID: String?
            let title: String
            let name: String?
            let files: Bool
            let isLocal: Bool
            let cwd: String?
            let filesPath: String
            let coreSession: Session?
            let web: String?
            let editor: String?
            let opened: [String]?
            let shown: String?
        }
        let captures: [Capture] = sessions.values.compactMap { session in
            guard session.args == nil || session.hostID != nil else { return nil }
            return Capture(
                id: session.id,
                hostID: session.hostID,
                coreID: session.args?["persist"] == true ? session.coreID : nil,
                title: session.title,
                name: session.name,
                files: session.showsFiles,
                isLocal: session.args == nil,
                cwd: session.cwd,
                filesPath: session.filesPath,
                coreSession: session.args == nil ? session.coreSession : nil,
                web: session.web.map { $0.url?.absoluteString ?? "" },
                editor: session.editor?.root,
                opened: session.editor.flatMap { $0.tabs.isEmpty ? nil : $0.tabs },
                shown: session.editor?.current
            )
        }
        Task.detached(priority: .utility) { [weak self] in
            var panes: [String: SavedWorkspace.Pane] = Dictionary(minimumCapacity: captures.count)
            for item in captures {
                let front = item.isLocal ? item.coreSession?.foreground().flatMap { Front(pid: pid_t($0)) } : nil
                panes[item.id] = .init(
                    hostID: item.hostID,
                    coreID: item.coreID,
                    title: item.title,
                    name: item.name,
                    files: item.files,
                    path: item.editor ?? (item.isLocal ? front?.folder ?? item.cwd ?? "" : item.filesPath),
                    program: front?.agent,
                    conversation: front?.conversation,
                    unasked: front?.unasked == true ? true : nil,
                    web: item.web,
                    editor: item.editor != nil ? true : nil,
                    opened: item.opened,
                    shown: item.shown
                )
            }
            let workspace = SavedWorkspace(layout: snapshotLayout, floating: floatingSnapshot, panes: panes)
            guard let data = try? JSONEncoder().encode(workspace), data != previous else { return }
            try? data.write(to: savedURL, options: .atomic)
            await MainActor.run { [weak self] in self?.lastSavedWorkspaceData = data }
        }
    }

    /// Once, at launch, when the hosts are loaded and the vault is open: the tabs of last time (`reopen`).
    /// What a reopened local shell is typed, by the agent that was in it; none while Settings' "Reopen Agents" is off.
    static var resumes: [String: String] {
        UserDefaults.standard.object(forKey: SettingsKey.resume) as? Bool ?? true ? Front.resumes : [:]
    }

    func reopenWorkspace() {
        guard !reopened, !vaultLocked else { return }
        reopened = true
        guard sessions.isEmpty, let savedURL, let data = try? Data(contentsOf: savedURL),
              let saved = try? JSONDecoder().decode(SavedWorkspace.self, from: data) else { return }
        reopen(saved)
    }

    /// Every tab and pane where it was. A terminal on a saved host attaches to the session it was, still running on
    /// the host (its tab goes if that has ended), an agent in it still at work; a files pane connects to its folder
    /// again; a local shell is a new one in the folder it was in, and one that had an agent in front is typed what
    /// starts that agent where it left off (`Front.resume`: the conversation that pane had, else the agent's latest).
    /// A pane whose host or login is gone is left out.
    func reopen(_ saved: SavedWorkspace, resuming resumes: [String: String] = Workspace.resumes) {
        layout.hydrate(saved.layout)
        var connects: [(TerminalSession, JSONObject)] = []
        for id in layout.splitTabs.flatMap(\.root.sessionIds) + saved.floating {
            guard let pane = saved.panes[id], sessions[id] == nil else {
                layout.removeSession(id)
                continue
            }
            let session = TerminalSession(title: pane.title, font: font, id: id)
            session.name = pane.name
            if let web = pane.web {
                session.show(WebPage(url: URL(string: web)))
                register(session)
                continue
            }
            if pane.editor == true, pane.hostID == nil {
                session.filesPath = pane.path
                showEditor(in: session)
                session.editor?.reopening = (pane.opened ?? [], pane.shown) // read by `start`'s task, which runs after this
                register(session)
                continue
            }
            guard let hostID = pane.hostID else {
                register(session)
                openLocal(session, in: pane.path.isEmpty ? nil : pane.path, typing: pane.program.flatMap {
                              Front.resume($0, conversation: pane.conversation, unasked: pane.unasked == true, among: resumes)
                          })
                continue
            }
            guard let host = connections.first(where: { $0.id == hostID }), let login = try? login(for: host),
                  login.password != nil || login.privateKey != nil, var args = try? connectArgs(for: host, login: login) else {
                layout.removeSession(id)
                continue
            }
            if pane.files {
                args = Self.forFiles(args)
            } else if let coreID = pane.coreID, args["persist"] == true {
                args = Self.forAttaching(args, to: coreID)
            }
            session.hostID = hostID
            session.showsFiles = pane.files
            session.filesPath = pane.path
            session.args = args
            if pane.editor == true {
                showEditor(in: session)
                session.editor?.reopening = (pane.opened ?? [], pane.shown)
            }
            register(session)
            connects.append((session, args))
        }
        floating = saved.floating.filter { sessions[$0] != nil }
        follow()
        focusActive()
        // One after another: a dozen tabs on one host do not all handshake in the same instant.
        Task {
            for (session, args) in connects where sessions[session.id] != nil {
                open(session, args)
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    /// A pane that would leave any pane of the tab under the least size (`Theme.paneLeast`) opens in a tab of its
    /// own instead.
    func place(_ sessionId: String, _ placement: Placement) {
        if case .beside(let side) = placement, let pane = layout.activePaneId, let root = layout.root,
           hasRoom(root.splitting(pane, with: LeafNode(id: "", sessionId: sessionId), side)) {
            layout.splitPane(pane, sessionId, side)
        } else {
            layout.openSessions([sessionId])
            layout.syncTitlebarOrder(layout.splitTabs.map { Self.key($0.id) })
        }
        follow()
    }

    private func hasRoom(_ panes: PaneNode) -> Bool {
        paneArea == .zero || PaneLayout(panes, in: CGRect(origin: .zero, size: paneArea)).panes.allSatisfy {
            $0.frame.width >= Theme.paneLeast.width && $0.frame.height >= Theme.paneLeast.height
        }
    }

    /// Keystrokes from one terminal, to its own session.
    func route(_ data: Data, from sessionId: String) { sessions[sessionId]?.send(data) }

    /// Closing a pane or tab: as upstream `closeSession` (src/services/closeSession.ts:14), a live SSH session gets its
    /// host's post-command and is disconnected, its tmux session killed; a connect in flight is cancelled.
    private func end(_ sessionId: String) {
        guard let session = sessions.removeValue(forKey: sessionId) else { return }
        noticed.remove(sessionId)
        fileProviders.removeValue(forKey: sessionId)?.close() // upstream panelSftpStore `closeSession`
        session.answer(.abort, via: core) // a connect still asking about its host key gives up
        let live = session.isAttached && !session.ended && !session.showsFiles // a files pane ran no pre-command either
        let closing = session.close(postCommand: connections.first { live && $0.id == session.hostID }.flatMap { inlineCommand($0, post: true) })
        // Closing ends the session on the host. One whose connection had dropped could not be reached to end it:
        // another connection of that host, if there is one, ends it. Then the host's list is read again.
        let unreached = session.isAttached && !session.ended || session.args?["persist"] != true ? nil : session.coreID
        if let key = liveKey(of: session) {
            Task {
                await closing.value
                if let unreached { _ = try? await connectedSession(of: key)?.coreSession?.endLiveSession(sessionId: unreached) }
                refreshLive(key)
            }
        }
    }

    // MARK: - Hosts

    /// Re-reads every list from the core: at launch, after unlocking and after each change.
    func reload() async {
        do {
            async let rawConnections: [Connection] = list(.connections)
            async let loadedFolders: [Folder] = list(.folders)
            async let loadedIdentities: [Identity] = list(.identities)
            async let loadedKeys: [SshKey] = list(.sshKeys)
            let filled = await withEnv(try await rawConnections)
            let (f, i, k) = try await (loadedFolders, loadedIdentities, loadedKeys)
            connections = filled
            hostNames = Dictionary(uniqueKeysWithValues: filled.map { host in
                (host.id, host.name.flatMap { $0.isEmpty ? nil : $0 } ?? host.host)
            })
            folders = f
            identities = i
            keys = k
        } catch {
            failure = Failure(title: "Couldn’t Load Saved Hosts", message: describe(error))
        }
    }

    /// The live rows of `kind`, decoded off the main actor.
    func list<Fields: LosslessFields>(_ kind: EntityKind) async throws -> [Lossless<Fields>] {
        let json = try await core.entityList(kind: kind)
        return try await Task.detached(priority: .userInitiated) {
            try JSONDecoder().decode([Lossless<Fields>].self, from: Data(json.utf8))
        }.value
    }

    // MARK: - Keys

    // shortcut: Ghostty's built-in keybinds (⌘T, ⌘W, ⌘D, ⌘K, ⌃Tab, ⇧⌘P…) take those chords while a terminal has focus,
    // so the menu bar gets first pick of every ⌘/⌃ chord here. Drop once SoltzTerminal clears Ghostty's keybinds.
    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handleKey(event) == true } ? nil : event
        }
        // Only a trackpad's scroll has phases: a wheel's is never a sweep.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                guard event.window?.identifier?.rawValue == "main", event.phase == .began || event.phase == .changed else { return }
                self?.sweep(began: event.phase == .began, at: event.locationInWindow, across: event.window?.frame.width ?? 0,
                            by: CGVector(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY), natural: event.isDirectionInvertedFromDevice)
            }
            return event
        }
    }

    // MARK: - The sidebar, hidden

    func setSidebar(hidden: Bool) {
        guard hidden != sidebarHidden else { return }
        withAnimation(Theme.motion) { sidebarHidden = hidden }
        if hidden { focusActive() } // the keys are not left in a list out of sight
    }

    /// Two fingers swept sideways in the left half of a window `width` wide, over the sidebar or the panes beside it
    /// (`point` from the window's bottom left): to the left it goes, to the right it is back. `natural` is the
    /// user's scrolling following the fingers.
    func sweep(began: Bool, at point: CGPoint, across width: CGFloat, by delta: CGVector, natural: Bool) {
        if began {
            let panes = sidebarHidden ? 0 : Theme.paneMargin + Theme.sidebarWidth // where the panes and the tabs begin
            // The tabs scroll sideways themselves.
            let onTabs = point.x > panes && point.y < Theme.bottomBar + Theme.paneGap
            swept = point.x <= max(panes, width / 2) && !onTabs ? .zero : nil
        }
        guard var total = swept else { return }
        total.dx += delta.dx
        total.dy += delta.dy
        swept = total
        // Sideways and meant: a list scrolled with a slant is no sweep.
        guard abs(total.dx) > Theme.sidebarSweep, abs(total.dx) > 2 * abs(total.dy) else { return }
        swept = nil
        setSidebar(hidden: (total.dx < 0) == natural)
    }

    func handleKey(_ event: NSEvent) -> Bool {
        // An editor pane with the keys has a few of its own (wrap, preview, its tabs), in no menu: a menu's key is
        // taken from every other pane too.
        if event.window?.identifier?.rawValue == "main", event.window?.attachedSheet == nil, !(event.window?.firstResponder is NSText),
           activeSession?.editor?.takes(event) == true { return true } // not from a field being typed in: ⌥Z is a letter there
        // Typing keeps ⇧⌘ with an arrow (select to the line's end, or the text's): the menu would open a pane instead.
        // The code editor's text is no NSText, so it is named too.
        if event.modifierFlags.isSuperset(of: [.command, .shift]), let text = event.window?.firstResponder,
           text is NSText || text is TextView, [.leftArrow, .rightArrow, .upArrow, .downArrow].contains(event.specialKey) {
            text.keyDown(with: event)
            return true
        }
        return !event.modifierFlags.isDisjoint(with: [.command, .control]) && NSApp.mainMenu?.performKeyEquivalent(with: event) == true
    }

    // MARK: - New tab, asked from the keyboard

    /// ⇧⌘+: that menu over "+"; with no tab on screen there is no host to ask about, so a local terminal.
    func askNewTab() {
        guard shown != nil, let view = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" })?.contentView else {
            newLocalTerminal()
            return
        }
        let menu = newTabMenu()
        let top = plusFrame.minY - menu.size.height - 4
        menu.popUp(positioning: nil, at: NSPoint(x: plusFrame.minX, y: view.isFlipped ? top : view.bounds.height - top), in: view)
    }
}

/// What a launch reopens: the layout and, for each pane, what opens it again. No secret is in it: a login is read
/// from the vault when the pane connects.
struct SavedWorkspace: Codable {
    struct Pane: Codable {
        /// The saved host it is on; nil for a local shell.
        var hostID: String?
        /// A persistent terminal's session on the host (`ssh_connect`'s `sessionId`), to attach to again.
        var coreID: String?
        var title: String
        /// What the user named it.
        var name: String?
        var files = false
        /// A files pane's folder; a local shell's directory.
        var path = ""
        /// The agent that was in front in a local shell (`Front.agent`). Optional, as `name` is: a file of before it
        /// has none.
        var program: String?
        /// The conversation that agent had open, by the agent's own id of it (`Front.conversation`).
        var conversation: String?
        /// That agent was started to ask no permission (`Front.unasked`), and is started so again.
        var unasked: Bool?
        /// A web pane's address (WebPane.swift).
        var web: String?
        /// A code editor on `path` (EditorPane.swift): this Mac's, or with `hostID` its host's (`files` is true too).
        var editor: Bool?
        /// An editor's open files in the order of their tabs, and the one shown. Optional: a file of before has none.
        var opened: [String]?
        var shown: String?
    }

    var layout: SnapshotLayout
    var floating: [String] = []
    /// By the session id the layout names.
    var panes: [String: Pane]
}

/// What the main window's alert says went wrong.
struct Failure {
    let title: String
    let message: String
}

/// What the Quick Connect sheet asks for.
struct ConnectForm: Identifiable {
    let id = UUID()
    /// The saved host it was opened for (it had no stored login), whose options the connect uses.
    var connection: Connection?
    /// The tab opens on the host's files, not its terminal.
    var files = false
    /// Save what was typed to `connection` (upstream "Connect & Save").
    var save = false
    var host = ""
    var port = 22
    var username = ""
    var useKey = false
    var password = ""
    var keyFile: URL?
    var passphrase = ""

    init() {}

    init(_ connection: Connection) {
        self.connection = connection
        host = connection.host
        port = connection.port == 0 ? 22 : Int(connection.port)
        username = connection.username
        useKey = connection.authType == .key
    }

    /// The host to connect: the saved one with the address typed over it, or a new unsaved one, as upstream's
    /// ephemeral quick-connect host.
    func target() throws -> Connection {
        var target = try connection ?? Connection(json: ["id": .string(UUID().uuidString.lowercased()), "tags": [],
                                                         "created_at": "", "updated_at": "", "clocks": [:]])
        target.host = host.trimmingCharacters(in: .whitespaces)
        target.port = UInt16(clamping: port)
        target.username = username
        return target
    }

    /// What was typed, in place of the host's stored login.
    func login(key: String?) -> Login {
        Login(username: username, password: useKey || password.isEmpty ? nil : password, privateKey: useKey ? key : nil,
              passphrase: useKey && !passphrase.isEmpty ? passphrase : nil)
    }

    var isComplete: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !username.isEmpty && (1...65535).contains(port)
            && (useKey ? keyFile != nil : true) && NewHostForm.isPlain(host) && NewHostForm.isPlain(username)
    }
}
