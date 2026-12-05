// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCore
import SoltzHostsUI
import SoltzModel
import SoltzWorkspace
import SwiftUI

/// One host row of the sidebar's card: a saved SSH host, a session whose host was deleted since, or This Mac.
struct HomeRow: Identifiable, Equatable {
    /// The workspace it opens.
    let id: String
    let name: String
    let detail: String
    var host: Connection?

    /// Whether a search finds the host itself: by its name, its address or its user.
    func matches(_ query: String) -> Bool {
        [name, detail, host?.username ?? ""].contains { $0.localizedStandardContains(query) }
    }
}

extension Workspace {
    /// The sidebar's host rows by group (a host folder of the vault): hosts in no group and This Mac first, then each group's hosts
    /// under its name (its path, for a folder inside another). Only SSH hosts are listed, the one type Soltz connects
    /// to; a session whose host is gone keeps a row while it lives. An empty group shows too, so a new one can be
    /// seen and filled, but not in a search: there only what was found shows, a host for itself or for what it holds
    /// (`finds`).
    func homeGroups(matching query: String = "") -> [(folder: Folder?, title: String?, rows: [HomeRow])] {
        let byID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func path(_ id: String?) -> String? {
            var names: [String] = [], next = id, seen: Set<String> = []
            while let id = next, let folder = byID[id], seen.insert(id).inserted {
                names.insert(folder.name, at: 0)
                next = folder.parentFolderID
            }
            return names.isEmpty ? nil : names.joined(separator: " / ")
        }
        func matches(_ row: HomeRow) -> Bool { query.isEmpty || row.matches(query) || finds(query, under: row.id) }
        let hosts = connections.filter { $0.connectionType == .ssh }.map { host in
            let name = host.name.flatMap { $0.isEmpty ? nil : $0 }
            let address = host.port == 22 || host.port == 0 ? host.host : "\(host.host):\(host.port)"
            return (folder: host.folderID.flatMap { byID[$0] }, row: HomeRow(id: host.id, name: name ?? address,
                                                                             detail: name == nil ? host.username : address, host: host))
        }
        let saved = Set(hosts.map(\.row.id))
        let orphans = Set(tabs.map(key(of:))).subtracting(saved.union([Self.thisMac])).sorted().map {
            HomeRow(id: $0, name: name(of: $0), detail: "Session")
        }
        let local = HomeRow(id: Self.thisMac, name: "Local terminal", detail: "This Mac")
        // Most recently used first, then by name.
        let byName = { (a: HomeRow, b: HomeRow) in
            let (x, y) = (a.host?.lastUsedAt ?? "", b.host?.lastUsedAt ?? "")
            return x != y ? x > y : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        let filed = Dictionary(grouping: hosts.filter { $0.folder != nil }, by: { $0.folder!.id })
        let filled = filed.compactMap { id, members in byID[id].map { (folder: $0, title: path(id) ?? $0.name, rows: members.map(\.row).sorted(by: byName)) } }
        let empty = folders.filter { $0.objectType == .connection && $0.deletedAt == nil && filed[$0.id] == nil }
            .map { (folder: $0, title: path($0.id) ?? $0.name, rows: [HomeRow]()) }
        let named = (filled + empty).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return ([(folder: Folder?.none, title: String?.none, rows: hosts.filter { $0.folder == nil }.map(\.row).sorted(by: byName) + orphans + [local])]
            + named.map { (folder: Optional($0.folder), title: Optional($0.title), rows: $0.rows) })
            // A group whose name matches shows all its hosts.
            .map { group in
                let named = !query.isEmpty && group.title?.localizedStandardContains(query) == true
                return (folder: group.folder, title: group.title, rows: named ? group.rows : group.rows.filter(matches))
            }
            .filter { !$0.rows.isEmpty || ($0.folder != nil && query.isEmpty) }
    }

    /// Whether a search finds something a host row holds: a project by its name, a session by the name it shows
    /// (`label(of:)`), one live on the host by its row's title.
    func finds(_ query: String, under row: String) -> Bool {
        projects(of: row).contains { $0.name.localizedStandardContains(query) }
            || sessions.values.contains { key(ofSession: $0.id) == row && label(of: $0).localizedStandardContains(query) }
            || liveRows(of: row).contains { $0.title.localizedStandardContains(query) }
    }

    /// Files `host` in a group, or in none.
    func move(_ host: Connection, toGroup folderID: String?) async throws {
        var host = connections.first { $0.id == host.id } ?? host
        host.folderID = folderID
        try await save(host, HostSecrets())
    }

    /// A new group, empty or with `host` as its first member.
    func newGroup(_ name: String, with host: Connection? = nil) async throws {
        let folder = try Folder(json: ["id": .string(UUID().uuidString.lowercased()), "name": .string(name), "created_at": "",
                                       "updated_at": "", "clocks": [:]])
        try await save(folder)
        if let host { try await move(host, toGroup: folder.id) }
    }

    func rename(_ folder: Folder, to name: String) async throws {
        var folder = folder
        folder.name = name
        try await save(folder)
    }

    /// Deletes a group and keeps its hosts: they leave it first, because deleting a folder deletes what it still holds.
    func deleteGroup(_ folder: Folder) async throws {
        let inside = Self.subtree(folder.id, folders.map { ($0.id, $0.parentFolderID) })
        for host in connections where host.folderID.map(inside.contains) == true { try await move(host, toGroup: nil) }
        try await delete(folder)
    }

    /// Whether a workspace has tabs: nil when it has none, true while any of its sessions lives.
    func liveState(_ key: String) -> Bool? {
        let mine = tabs(of: key)
        guard !mine.isEmpty else { return nil }
        return mine.contains { !hasEnded($0) }
    }

    /// A row's Open: back to the host's tab when it has one, else a new connection (or local shell).
    func open(_ key: String) {
        if liveState(key) != nil { show(key) } else { openTab(for: Dragged(kind: .host, id: key)) }
    }
}

/// What the group card names: a new group (`host` moves into it, if given) or `folder` renamed.
struct GroupNaming: Identifiable {
    let id = UUID()
    var folder: Folder?
    var host: Connection?
    var name = ""
}

/// Pre-indexed sidebar session state for one host, computed in a single O(T) pass per `HomeView` update.
struct HostSidebarEntry {
    let sessions: [TerminalSession]
    let rows: [SessionRowItem]
    let live: Bool?
}

struct SessionRowItem: Identifiable {
    /// Stable across split-pane closes: keyed by tab+host for tabbed rows, or session id for floating panes.
    let id: String
    let tab: SplitTab?
    let sessions: [TerminalSession]
}

/// The sidebar: a tree in one glass card. Groups are folders of hosts, and each host holds its open sessions (terminals
/// and files) as a folder holds files; both close and open from their chevron. A click shows a session, or the tab of
/// a host that has some; Return, a double-click or the row's "+" opens a host. Arrows move through hosts and sessions.
/// A host or a session dragged onto the main panel opens a new tab there.
struct HomeView: View {
    @Environment(Workspace.self) private var workspace
    @ViewState private var selection: String?
    @ViewState private var query = ""
    @ViewState private var pendingDelete: Connection?
    @ViewState private var pendingGroupDelete: Folder?
    /// The closed groups' and hosts' ids, comma-separated (what `AppStorage` can hold; the key is from when only
    /// groups closed).
    @AppStorage("homeCollapsedGroups") private var closedRows = ""
    @FocusState private var focused: Bool

    /// Nothing is closed to a filter: what is typed is looked for everywhere.
    private var closed: Set<String> { query.isEmpty ? Set(closedRows.split(separator: ",").map(String.init)) : [] }

    /// Single-pass O(T) grouping of open tabs and floating panes by host key.
    private func indexSessions() -> [String: HostSidebarEntry] {
        var sessionsByHost: [String: [TerminalSession]] = [:]
        var rowsByHost: [String: [SessionRowItem]] = [:]
        var hasTabs: Set<String> = []
        var hasLiveTab: Set<String> = []
        for tab in workspace.tabs {
            let tabAlive = !workspace.hasEnded(tab)
            var byHost: [String: [TerminalSession]] = [:]
            var hostOrder: [String] = []
            for sid in tab.root.sessionIds {
                guard let s = workspace.sessions[sid] else { continue }
                let key = s.hostID ?? Workspace.thisMac
                if byHost[key] == nil { hostOrder.append(key) }
                byHost[key, default: []].append(s)
            }
            for key in hostOrder {
                guard let group = byHost[key] else { continue }
                hasTabs.insert(key)
                if tabAlive { hasLiveTab.insert(key) }
                sessionsByHost[key, default: []].append(contentsOf: group)
                rowsByHost[key, default: []].append(SessionRowItem(id: "tab:\(tab.id):\(key)", tab: tab, sessions: group))
            }
        }
        for sid in workspace.floating {
            guard let s = workspace.sessions[sid] else { continue }
            let key = s.hostID ?? Workspace.thisMac
            sessionsByHost[key, default: []].append(s)
            rowsByHost[key, default: []].append(SessionRowItem(id: "float:\(sid)", tab: nil, sessions: [s]))
        }
        var result: [String: HostSidebarEntry] = Dictionary(minimumCapacity: sessionsByHost.count)
        for (key, list) in sessionsByHost {
            let live: Bool? = hasTabs.contains(key) ? hasLiveTab.contains(key) : nil
            result[key] = HostSidebarEntry(sessions: list, rows: rowsByHost[key] ?? [], live: live)
        }
        return result
    }

    var body: some View {
        let groups = workspace.homeGroups(matching: query)
        let closed = closed
        let byHost = indexSessions()
        let rows = groups.flatMap { group in group.folder.map { closed.contains($0.id) } == true ? [] : group.rows }
        // What the arrows step through: each host, then the sessions it shows.
        let ids = rows.flatMap { row -> [String] in
            let entry = byHost[row.id]
            let empty = entry?.sessions.isEmpty ?? true
            let placed = arrange(entry?.rows ?? [], under: row)
            let seen = placed.projects.flatMap { closed.contains(Self.rowID($0.project)) ? [] : $0.rows } + placed.loose
            return [row.id] + (closed.contains(row.id) || empty ? []
                : seen.map { Self.shown(of: $0, selection: selection).id } + placed.live.map(\.id))
        }
        let active = workspace.shown == nil ? nil : workspace.activeSession?.id
        VStack(alignment: .leading, spacing: 0) {
            header
            search(ids)
            SidebarCanvas(workspace: workspace, groups: groups, closed: closed, byHost: byHost, query: query, arrange: arrange,
                          selection: $selection, toggle: toggle, focusSearch: { focused = true },
                          deleteHost: { pendingDelete = $0 }, deleteGroup: { pendingGroupDelete = $0 }, regroup: regroup)
            // A folder from Finder is a project of This Mac, kept here (`addProjects`), as Add Project… keeps one.
            .overlay {
                FileDrop { over in
                    if over, workspace.dropTarget != Self.fileZone { workspace.dropTarget = Self.fileZone }
                    else if !over, workspace.dropTarget == Self.fileZone { workspace.dropTarget = nil }
                } onDrop: { workspace.addProjects($0) }
            }
            .dropOutline(workspace.dropTarget == Self.fileZone, radius: Theme.rowPill / 2 - 4)
            HomeFooterCanvas()
        }
        .frame(width: Theme.sidebarWidth)
        // A pane beside the panes, so their radius.
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.paneRadius, style: .continuous))
        // The first row stays selected until the user picks another (the list fills in once the hosts load).
        // A session in a closed host is among no rows and is the selection still: its host's row stands for it
        // (`mark`). Taken for gone, the pill went to the first row whenever a folder closed.
        .onChange(of: ids, initial: true) { old, ids in
            let listed = { (id: String?) in id.map { ids.contains($0) || workspace.sessions[$0] != nil } ?? false }
            if selection == old.first || !listed(selection) {
                selection = active.flatMap { listed($0) ? $0 : nil } ?? ids.first
            }
        }
        // The pill follows the session that has the keys, however it got them (a click here or in a pane, a tab below).
        .onChange(of: active) { if let key = $1 { selection = key } }
        .onAppear { focused = true }
        // The last session closed: the keyboard is the search's again.
        .onChange(of: workspace.shown) { if $1 == nil { focused = true } }
        .confirmationDialog("Delete “\(pendingDelete.map { $0.name ?? $0.host } ?? "")”?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible, presenting: pendingDelete) { host in
            Button("Delete", role: .destructive) { workspace.change("Couldn’t Delete the Host") { try await workspace.delete(host) } }
        } message: { _ in
            Text("Its open sessions keep running.")
        }
        .confirmationDialog("Delete Group “\(pendingGroupDelete?.name ?? "")”?", isPresented: Binding(
            get: { pendingGroupDelete != nil }, set: { if !$0 { pendingGroupDelete = nil } }
        ), titleVisibility: .visible, presenting: pendingGroupDelete) { folder in
            Button("Delete Group", role: .destructive) { workspace.change("Couldn’t Delete the Group") { try await workspace.deleteGroup(folder) } }
        } message: { _ in
            Text("Its hosts stay in the list, in no group.")
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Hosts").font(Theme.title)
            Spacer()
            Button("New Group", systemImage: "folder.badge.plus") { workspace.naming = GroupNaming() }
                .labelStyle(.iconOnly)
                .buttonStyle(Pill(circle: true, height: Theme.addButton, font: Theme.chrome))
                .help("New Group")
            Button("New Host", systemImage: "plus") { workspace.newHost = NewHostForm() }
                .labelStyle(.iconOnly)
                .buttonStyle(Pill(prominent: true, circle: true, height: Theme.addButton))
                .help("New Host")
        }
        .padding(.leading, Theme.cardInset)
        .padding(.trailing, Theme.rowInset + 5)
        .frame(height: Theme.headerHeight)
    }

    /// Search: it has the keyboard while no terminal does, so typing searches, the arrows move through what is found
    /// and Return opens it.
    private func search(_ ids: [String]) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search", text: $query, prompt: Text("Hosts, projects, sessions"))
                .textFieldStyle(.plain)
                .focused($focused)
                .onKeyPress(.downArrow) { move(1, in: ids) }
                .onKeyPress(.upArrow) { move(-1, in: ids) }
                .onKeyPress(.return) {
                    guard let selection, ids.contains(selection) else { return .ignored }
                    if workspace.sessions[selection] != nil {
                        workspace.reveal(selection)
                    } else if let live = workspace.liveRow(selection) {
                        workspace.join(live)
                    } else {
                        workspace.open(selection)
                    }
                    return .handled
                }
                .onKeyPress(.escape) {
                    guard !query.isEmpty else { return .ignored }
                    query = ""
                    return .handled
                }
            if !query.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
        .animation(Theme.motion, value: query.isEmpty)
        .font(Theme.body)
        .padding(.horizontal, Theme.cardInset - Theme.rowInset)
        .frame(height: Theme.searchField)
        .background(.fill.quaternary, in: .rect(cornerRadius: Theme.rowPill / 2 - 4, style: .continuous))
        .padding(.horizontal, Theme.rowInset)
        .padding(.bottom, 6)
    }

    // MARK: Tree

    private func toggle(_ id: String) {
        var ids = Set(closedRows.split(separator: ",").map(String.init))
        if !ids.insert(id).inserted { ids.remove(id) }
        closedRows = ids.sorted().joined(separator: ",")
    }

    /// A host's rows by project: each project of the host with the tabs in it (a tab of several panes is in its first
    /// pane's that has one), one kept by hand with none, the tabs in no project, and the sessions live on the host.
    /// In a search, of a host not found by its own name only what was found: a project found by its name with all
    /// its tabs, else a tab's sessions found by theirs.
    private func arrange(_ rows: [SessionRowItem], under row: HomeRow)
        -> (projects: [(project: Project, rows: [SessionRowItem])], loose: [SessionRowItem], live: [LiveRow]) {
        let projects = workspace.projects(of: row.id)
        let home = { (item: SessionRowItem) in item.sessions.lazy.compactMap { workspace.project(of: $0) }.first }
        let all = (projects: projects.map { project in (project: project, rows: rows.filter { home($0) === project }) },
                   loose: projects.isEmpty ? rows : rows.filter { home($0) == nil }, live: workspace.liveRows(of: row.id))
        guard !query.isEmpty, !row.matches(query) else { return all }
        let has = { (text: String) in text.localizedStandardContains(query) }
        // A tab of several panes is the panes found: the row is called by one of them.
        let found = { (items: [SessionRowItem]) in
            items.compactMap { item in
                let sessions = item.sessions.filter { has(workspace.label(of: $0)) }
                return sessions.isEmpty ? nil : SessionRowItem(id: item.id, tab: item.tab, sessions: sessions)
            }
        }
        let some = (projects: all.projects.compactMap { group in
            if has(group.project.name) { return group }
            let rows = found(group.rows)
            return rows.isEmpty ? nil : (project: group.project, rows: rows)
        }, loose: found(all.loose), live: all.live.filter { has($0.title) })
        // Nothing found under it: its group's name was, and that shows all of its hosts.
        return some.projects.isEmpty && some.loose.isEmpty && some.live.isEmpty ? all : some
    }

    /// A project's name among the closed rows, which are kept as one line with commas between.
    /// `dropTarget` while files from Finder are over the list.
    private static let fileZone = "sidebar-files"

    static func rowID(_ project: Project) -> String {
        "project:" + project.id.replacingOccurrences(of: "\0", with: ":").replacingOccurrences(of: ",", with: "%2C")
    }

    /// The session a row of several stands for: the one that has the keys, else the one its tab shows, else the first.
    static func shown(of item: SessionRowItem, selection: String?) -> TerminalSession {
        let row = item.sessions
        return row.first { $0.id == selection }
            ?? row.first { $0.id == item.tab?.root.findLeaf(item.tab?.activePaneId)?.sessionId }
            ?? row[0]
    }

    private func regroup(_ host: Connection, _ folderID: String?) {
        guard host.folderID != folderID else { return }
        workspace.change("Couldn’t Move the Host") { try await workspace.move(host, toGroup: folderID) }
    }

    private func move(_ step: Int, in ids: [String]) -> KeyPress.Result {
        guard !ids.isEmpty else { return .handled }
        let index = selection.flatMap(ids.firstIndex) ?? (step > 0 ? -1 : ids.count)
        selection = ids[min(max(index + step, 0), ids.count - 1)]
        return .handled
    }
}

@MainActor
enum HomeLayout {
    static func inset(_ level: Int) -> CGFloat { 6 + CGFloat(level) * Theme.treeIndent }
    static func pillStart(_ level: Int) -> CGFloat { level == 0 ? 0 : inset(level - 1) + Theme.treeSlot }
}
