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
/// The frame of a row under a host, an open session's or a live one's: its pill, and where its content starts.
private struct Leaf<Highlight: View>: ViewModifier {
    let start: CGFloat
    let pill: CGFloat
    @ViewBuilder let highlight: Highlight

    func body(content: Content) -> some View {
        content
            .padding(.leading, start - pill)
            .padding(.trailing, 4)
            .frame(height: Theme.sessionRow)
            .background { highlight }
            .padding(.leading, pill)
            .padding(.vertical, 1)
            .contentShape(.rect)
    }
}

struct GroupNaming: Identifiable {
    let id = UUID()
    var folder: Folder?
    var host: Connection?
    var name = ""
}

/// New group and Rename group as a card: New host's rows, for one name.
struct GroupSheet: View {
    @ViewState var form: GroupNaming
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let name = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 0) {
            Text(form.folder == nil ? "New group" : "Rename group").font(Theme.title)
                .padding(.horizontal, Theme.sheetInset).padding(.top, 20)
                .accessibilityAddTraits(.isHeader)
            Form {
                Section {
                    TextField("Name", text: $form.name, prompt: Text("Group name"))
                } footer: {
                    if let host = form.host {
                        Text("“\(host.name.flatMap { $0.isEmpty ? nil : $0 } ?? host.host)” moves into it.")
                    } else if form.folder == nil {
                        Text("Drag hosts onto it, or right-click a host and choose Move to Group.")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            SheetActions(action: form.folder == nil ? "Create" : "Rename", disabled: name.isEmpty || name == form.folder?.name,
                         cancel: { dismiss() }) {
                let form = form
                workspace.change("Couldn’t Save the Group") {
                    if let folder = form.folder { try await workspace.rename(folder, to: name) }
                    else { try await workspace.newGroup(name, with: form.host) }
                }
                dismiss()
            }
        }
        .frame(width: Theme.sheetWidth)
        .glassSheet()
    }
}

/// Pre-indexed sidebar session state for one host, computed in a single O(T) pass per `HomeView` update.
private struct HostSidebarEntry {
    let sessions: [TerminalSession]
    let rows: [SessionRowItem]
    let live: Bool?
}

private struct SessionRowItem: Identifiable {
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
    @Namespace private var pill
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
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if query.isEmpty { NeedsYou() }
                    // A group is its folder (nil: the hosts in none), so rows keep their place while a search narrows.
                    ForEach(groups, id: \.folder?.id) { group in
                        section(group.folder, group.title, group.rows, closed, byHost)
                    }
                    if rows.isEmpty, !query.isEmpty {
                        Text("Nothing matches “\(query)”").font(Theme.body).foregroundStyle(.secondary)
                            .padding(.horizontal, Theme.cardInset - Theme.rowInset).frame(height: Theme.rowHeight)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, Theme.rowInset)
                .animation(Theme.motion, value: selection)
                .animation(Theme.motion, value: closedRows) // the rows follow a folder opening or closing
                .animation(Theme.motion, value: ids) // and what a search finds, hosts loading, added, deleted, sessions opening
                .animation(Theme.motion, value: workspace.dropTarget)
                .animation(Theme.motion, value: workspace.needing.map(\.id))
            }
            .scrollBounceBehavior(.basedOnSize)
            // A folder from Finder is a project of This Mac, kept here (`addProjects`), as Add Project… keeps one.
            .overlay {
                FileDrop { over in
                    if over, workspace.dropTarget != Self.fileZone { workspace.dropTarget = Self.fileZone }
                    else if !over, workspace.dropTarget == Self.fileZone { workspace.dropTarget = nil }
                } onDrop: { workspace.addProjects($0) }
            }
            .dropOutline(workspace.dropTarget == Self.fileZone, radius: Theme.rowPill / 2 - 4)
            HomeFooterView()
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

    /// One group: its folder row, then its hosts a level in, each with its sessions a level further. The hosts in no
    /// group stand at the top level. A host dropped anywhere on a group joins it; on the hosts in none, it leaves its
    /// group.
    private func section(_ folder: Folder?, _ title: String?, _ rows: [HomeRow], _ closed: Set<String>,
                         _ byHost: [String: HostSidebarEntry]) -> some View {
        let isClosed = folder.map { closed.contains($0.id) } == true
        let zone = folder?.id ?? ""
        let level = folder == nil ? 0 : 1
        return VStack(alignment: .leading, spacing: 0) {
            if let folder, let title {
                GroupRowView(folder: folder, title: title, count: rows.count, closed: isClosed,
                             selected: selection == folder.id, pill: pill,
                             onToggle: { toggle(folder.id) },
                             onDelete: { pendingGroupDelete = folder })
            }
            if !isClosed {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { host in
                        let entry = byHost[host.id]
                        let sessions = entry?.sessions ?? []
                        let hostClosed = closed.contains(host.id)
                        let mark = hostClosed ? sessions.first { $0.id == selection }?.id ?? host.id : host.id
                        HostRowView(row: host, level: level, sessions: sessions, live: entry?.live,
                                    closed: hostClosed, selected: selection == mark, pill: pill,
                                    onToggle: { toggle(host.id) },
                                    onSelect: { id, focusSearch in
                                        selection = id
                                        if focusSearch { focused = true }
                                    },
                                    onRegroup: { if let connection = host.host { regroup(connection, $0) } },
                                    onDelete: { pendingDelete = $0 })
                            .transition(.opacity)
                        let placed = arrange(entry?.rows ?? [], under: host)
                        if !hostClosed, !sessions.isEmpty || !placed.projects.isEmpty {
                            VStack(spacing: 0) {
                                // The host's tabs by the project they are in, each project a folder of its tabs;
                                // then the tabs in none.
                                ForEach(placed.projects, id: \.project.id) { group in
                                    let folded = closed.contains(Self.rowID(group.project))
                                    ProjectRowView(project: group.project, level: level + 1, closed: folded, empty: group.rows.isEmpty,
                                                   pill: pill, onToggle: { toggle(Self.rowID(group.project)) })
                                        .transition(.opacity)
                                    if !folded, !group.rows.isEmpty {
                                        VStack(spacing: 0) {
                                            ForEach(group.rows) { item in
                                                let shownSession = Self.shown(of: item, selection: selection)
                                                SessionRowView(item: item, shown: shownSession, level: level + 2,
                                                               selected: selection == shownSession.id, pill: pill,
                                                               onSelect: { selection = $0 })
                                                    .transition(.opacity)
                                            }
                                        }
                                        .background(alignment: .leading) { HomeLayout.guide(level: level + 1) }
                                        .transition(.opacity)
                                    }
                                }
                                ForEach(placed.loose) { item in
                                    let shownSession = Self.shown(of: item, selection: selection)
                                    SessionRowView(item: item, shown: shownSession, level: level + 1,
                                                   selected: selection == shownSession.id, pill: pill,
                                                   onSelect: { selection = $0 })
                                        .transition(.opacity)
                                }
                                ForEach(placed.live) { live in
                                    LiveRowView(row: live, level: level + 1, selected: selection == live.id, pill: pill)
                                        .transition(.opacity)
                                }
                            }
                            .background(alignment: .leading) { HomeLayout.guide(level: level) }
                            .transition(.opacity)
                        }
                    }
                    if folder != nil, rows.isEmpty {
                        Text("Drag a host here").font(Theme.caption).foregroundStyle(.tertiary)
                            .padding(.leading, HomeLayout.inset(1) + Theme.treeSlot)
                            .frame(maxWidth: .infinity, minHeight: Theme.sessionRow, alignment: .leading)
                    }
                }
                .background(alignment: .leading) { if folder != nil { HomeLayout.guide(level: 0) } }
                .transition(.opacity)
            }
        }
        .padding(.top, folder == nil ? 0 : Theme.paneGap) // a group stands a little apart from what is above it
        .dropOutline(workspace.dropTarget == zone, radius: Theme.rowPill / 2 - 4)
        .dropDestination(for: Dragged.self) { drags, _ in
            guard let host = workspace.connections.first(where: { host in drags.contains { $0.kind == .host && $0.id == host.id } }) else { return false }
            regroup(host, folder?.id)
            return true
        } isTargeted: { over in
            if over { workspace.dropTarget = zone } else if workspace.dropTarget == zone { workspace.dropTarget = nil }
        }
    }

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

    private static func rowID(_ project: Project) -> String {
        "project:" + project.id.replacingOccurrences(of: "\0", with: ":").replacingOccurrences(of: ",", with: "%2C")
    }

    /// The session a row of several stands for: the one that has the keys, else the one its tab shows, else the first.
    private static func shown(of item: SessionRowItem, selection: String?) -> TerminalSession {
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
private enum HomeLayout {
    static func inset(_ level: Int) -> CGFloat { 6 + CGFloat(level) * Theme.treeIndent }
    static func pillStart(_ level: Int) -> CGFloat { level == 0 ? 0 : inset(level - 1) + Theme.treeSlot }

    static func guide(level: Int) -> some View {
        Rectangle().fill(.separator).frame(width: 1).padding(.leading, inset(level) + Theme.treeSlot / 2).padding(.vertical, 2)
            .accessibilityHidden(true)
    }

    static func chevron(visible: Bool, closed: Bool, toggle: @escaping () -> Void) -> some View {
        ZStack {
            if visible {
                Button(closed ? "Open" : "Close", systemImage: "chevron.right", action: toggle)
                    .labelStyle(.iconOnly).buttonStyle(.plain)
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(closed ? 0 : 90))
                    .frame(width: Theme.treeSlot, height: Theme.treeSlot).contentShape(.rect)
                    .transition(.opacity)
            }
        }
        .frame(width: Theme.treeSlot)
        .animation(Theme.motion, value: closed)
    }

    @ViewBuilder static func highlight(hovering: Bool, selected: Bool, pill: Namespace.ID) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.rowPill / 2 - 4, style: .continuous)
        shape.fill(.fill.quaternary).opacity(hovering && !selected ? 1 : 0)
        if selected {
            // Lighter than the card in both appearances: white in light mode, translucent white in dark. One
            // pill for the list, so it glides from row to row.
            shape.fill(Color(nsColor: .controlColor)).matchedGeometryEffect(id: "selection", in: pill)
        }
    }
}

private struct HomeFooterView: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        VStack(spacing: 0) {
            Divider().padding(.horizontal, Theme.rowInset).padding(.top, 7)
            HStack {
                if let release = workspace.updates.available {
                    Button("Update to \(release.version)", systemImage: "arrow.down.circle.fill") { workspace.updates.open(release) }
                        .buttonStyle(.plain)
                        .fontWeight(.medium)
                        .help("Soltz \(release.version) is available; opens its download page")
                        .transition(.opacity)
                } else {
                    Text("No account. Free, forever.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Settings") { workspace.showingSettings = true }
                    .buttonStyle(.plain)
                    .fontWeight(.medium)
                    .help("Terminal font and size")
            }
            .font(Theme.body)
            .padding(.horizontal, Theme.cardInset)
            .frame(height: Theme.footerHeight)
        }
    }
}

/// A group as a folder: local hover state so pointer motion only redraws this row.
private struct GroupRowView: View {
    let folder: Folder
    let title: String
    let count: Int
    let closed: Bool
    let selected: Bool
    let pill: Namespace.ID
    let onToggle: () -> Void
    let onDelete: () -> Void
    @Environment(Workspace.self) private var workspace
    @ViewState private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            HomeLayout.chevron(visible: true, closed: closed, toggle: onToggle)
            Image(systemName: closed ? "folder.fill" : "folder").foregroundStyle(.secondary).frame(width: Theme.treeIcon)
                .contentTransition(.symbolEffect(.replace)).accessibilityHidden(true)
            // Quieter than a host's name: a folder is where hosts are, not something to open.
            Text(title).font(Theme.bodyMedium).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Text("\(count)").font(Theme.chromeRegular).monospacedDigit().foregroundStyle(.tertiary)
        }
        .padding(.leading, HomeLayout.inset(0))
        .padding(.trailing, Theme.cardInset - Theme.rowInset)
        .frame(height: Theme.treeRow)
        .background { HomeLayout.highlight(hovering: hovering, selected: selected, pill: pill) }
        .animation(Theme.motion, value: hovering)
        .onHover { hovering = $0 }
        .padding(.vertical, 1) // a host row's pitch
        .contentShape(.rect)
        .onTapGesture(perform: onToggle)
        .contextMenu {
            Button("Rename…") { workspace.naming = GroupNaming(folder: folder, name: folder.name) }
            Button("Delete Group…", role: .destructive, action: onDelete)
        }
        .help(closed ? "Show this group’s hosts" : "Hide this group’s hosts")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), group, \(count) hosts")
        .accessibilityValue(closed ? "Collapsed" : "Expanded")
        .accessibilityAddTraits([.isHeader, .isButton])
    }
}

/// A host, the folder of its sessions: local hover state so moving across hosts never invalidates sibling rows.
private struct HostRowView: View {
    let row: HomeRow
    let level: Int
    let sessions: [TerminalSession]
    let live: Bool?
    let closed: Bool
    let selected: Bool
    let pill: Namespace.ID
    let onToggle: () -> Void
    let onSelect: (String?, Bool) -> Void
    let onRegroup: (String?) -> Void
    let onDelete: (Connection) -> Void
    @Environment(Workspace.self) private var workspace
    @ViewState private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            HomeLayout.chevron(visible: false, closed: closed, toggle: {}) // its slot: the chevron lies over the row, below
            Image(systemName: row.id == Workspace.thisMac ? "laptopcomputer" : "server.rack")
                .foregroundStyle(live == true ? .primary : .secondary).frame(width: Theme.treeIcon).accessibilityHidden(true)
            Text(row.name).font(Theme.bodyMedium).lineLimit(1).layoutPriority(1)
            if let live {
                Circle().fill(live ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary)).frame(width: 6, height: 6)
                    .help(live ? "Connected" : "Session ended")
                    .transition(.opacity)
            }
            Spacer(minLength: 8)
            // One slot for what the row says and what it does, keeping steady horizontal padding under the pointer.
            ZStack(alignment: .trailing) {
                if hovering {
                    // What to open on it: its terminal or its files.
                    Menu {
                        NewItems(host: row.id)
                    } label: {
                        Image(systemName: "plus").font(.system(size: Theme.paneIcon)).foregroundStyle(.secondary)
                            .frame(width: Theme.paneButton, height: Theme.paneButton).contentShape(.circle)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("New tab on \(row.name): a terminal, an agent, an editor, files or a page")
                    .accessibilityLabel("New Tab")
                    .transition(Theme.arrival)
                } else {
                    Text(closed && !sessions.isEmpty ? "\(sessions.count)" : row.detail)
                        .font(Theme.chromeRegular).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                        .padding(.trailing, Theme.cardInset - Theme.rowInset - 4)
                        .transition(.opacity)
                }
            }
        }
        .padding(.leading, HomeLayout.inset(level) - HomeLayout.pillStart(level))
        .padding(.trailing, 4)
        .frame(height: Theme.treeRow)
        .animation(Theme.motion, value: live) // the dot arrives, greys and leaves with its session
        .animation(Theme.motion, value: hovering)
        .background { HomeLayout.highlight(hovering: hovering, selected: selected, pill: pill) }
        .padding(.leading, HomeLayout.pillStart(level))
        .padding(.vertical, 1)
        .contentShape(.rect)
        // One gesture for both clicks, told apart by the event's own count, as a session's row has: with a gesture of
        // two taps beside a simultaneous one of one, clicks on the list were reported late and at times not taken.
        .onTapGesture {
            let second = NSApp.currentEvent?.clickCount == 2
            // A host with sessions shows its tab (the pill goes to the session shown); one without is only selected.
            if live != nil {
                workspace.show(row.id)
                onSelect(workspace.activeSession?.id, false)
            } else {
                onSelect(row.id, !second)
            }
            // And, as a group's row does, it opens or closes its folder; the second click of two gives it back as
            // it was, and connects a host that has no tab.
            if !sessions.isEmpty { onToggle() }
            if second { workspace.open(row.id) }
        }
        // Onto a group (a saved host joins it), or onto the main panel: a new tab on this host.
        .draggable(Dragged(kind: .host, id: row.id)) {
            DragChip(title: row.name, systemImage: row.host == nil ? "laptopcomputer" : "server.rack")
        }
        // The chevron lies over the row, not in it: a click on it is the folder's alone. In the row, it would be the
        // row's as well, which opens or closes the folder too: twice, so not at all.
        .overlay(alignment: .leading) {
            HomeLayout.chevron(visible: !sessions.isEmpty, closed: closed, toggle: onToggle)
                .padding(.leading, HomeLayout.inset(level))
        }
        .onHover { hovering = $0 } // over the chevron too
        .contextMenu { hostMenu }
        .accessibilityElement(children: .combine)
        .accessibilityValue(live == true ? "Connected" : live == false ? "Session ended" : "")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { workspace.open(row.id) }
    }

    @ViewBuilder private var hostMenu: some View {
        Button("New Terminal Tab") { workspace.openTab(for: Dragged(kind: .host, id: row.id)) }
        if row.id == Workspace.thisMac { Button("Add Project…") { workspace.addProject() } }
        if let host = row.host {
            Button("New Files Tab") { workspace.connect(to: host, files: true) }
            Divider()
            Button("Edit…") { workspace.editing = host }
            Button("Duplicate") { workspace.change("Couldn’t Duplicate the Host") { try await workspace.duplicate(host) } }
            Menu("Move to Group") {
                let groups = workspace.folders.filter { $0.objectType == .connection && $0.deletedAt == nil }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                Toggle("None", isOn: Binding(get: { host.folderID == nil }, set: { _ in onRegroup(nil) }))
                ForEach(groups) { folder in
                    Toggle(folder.name, isOn: Binding(get: { host.folderID == folder.id }, set: { _ in onRegroup(folder.id) }))
                }
                Divider()
                Button("New Group…") { workspace.naming = GroupNaming(host: host) }
            }
            Divider()
            Button("Delete…", role: .destructive) { onDelete(host) }
        }
    }
}

/// A tab of the host above it, as a file in its folder: local hover and inline rename state.
private struct SessionRowView: View {
    let item: SessionRowItem
    let shown: TerminalSession
    let level: Int
    let selected: Bool
    let pill: Namespace.ID
    let onSelect: (String) -> Void
    @Environment(Workspace.self) private var workspace
    @ViewState private var hovering = false
    @ViewState private var draft = ""
    @FocusState private var naming: Bool

    var body: some View {
        let row = item.sessions
        let session = shown
        let id = session.id
        let ended = row.allSatisfy(\.ended)
        let title = item.tab?.name ?? workspace.label(of: session)
        let symbol = session.symbol
        let agent = workspace.agent(in: row.map(\.id))
        let close = { row.forEach { workspace.close($0.id) } }
        let renaming = workspace.renaming == id
        let rename = { workspace.renaming = id }
        // What is typed names the session; left as it was, the session keeps the name its shell gives it.
        let named = {
            if workspace.renaming == id, draft != title { workspace.rename(id, to: draft) }
            workspace.renaming = nil
        }
        HStack(spacing: 4) {
            // The icon of the pane it stands for; over it the top edge of each card under it, a stack of the tab's panes.
            Image(systemName: symbol).font(Theme.chromeRegular)
                .overlay(alignment: .top) {
                    ForEach(1..<min(row.count, Theme.stackMost + 1), id: \.self) { under in
                        Capsule().frame(height: Theme.stackLine).padding(.horizontal, CGFloat(under) * Theme.stackRise)
                            .offset(y: -CGFloat(under) * Theme.stackRise)
                    }
                }
                .offset(y: CGFloat(min(row.count - 1, Theme.stackMost)) * Theme.stackRise / 2) // the stack, not its top card, is centred
                .foregroundStyle(.secondary).frame(width: Theme.treeIcon).accessibilityHidden(true)
            if renaming {
                TextField("Name", text: $draft, prompt: Text(session.showsFiles ? "Files" : session.title))
                    .textFieldStyle(.plain).font(Theme.body)
                    .focused($naming)
                    .onAppear {
                        draft = title
                        naming = true
                    }
                    .onSubmit {
                        named()
                        workspace.focusActive()
                    }
                    .onExitCommand {
                        workspace.renaming = nil
                        workspace.focusActive()
                    }
                    .onChange(of: naming) { if !$1 { named() } } // a click elsewhere keeps what was typed, as in Finder
            } else {
                Text(title).font(Theme.body).lineLimit(1)
            }
            Spacer(minLength: 4)
            // Fixed trailing slot so hovering Close never shifts the row's label.
            ZStack {
                if hovering, !renaming {
                    Button("Close", systemImage: "xmark", action: close)
                        .labelStyle(.iconOnly).buttonStyle(PaneButton())
                        .help(row.count == 1 ? "Close this session" : "Close these \(row.count) sessions")
                        .transition(Theme.arrival)
                } else if let agent, !ended {
                    // Where Close comes under the pointer, as a tab's state is.
                    AgentMark(agent: agent, program: workspace.program(in: row.map(\.id)), size: 10).transition(Theme.arrival)
                }
            }
            .frame(width: Theme.paneButton)
        }
        .foregroundStyle(ended ? .secondary : .primary)
        .modifier(Leaf(start: HomeLayout.inset(level) + Theme.treeSlot + 4, pill: HomeLayout.pillStart(level)) {
            HomeLayout.highlight(hovering: hovering, selected: selected, pill: pill)
        })
        .animation(Theme.motion, value: hovering)
        .onHover { hovering = $0 }
        .onTapGesture {
            // The second click of a double click names it; a tap gesture of its own for two would hold back the first.
            if NSApp.currentEvent?.clickCount == 2 { return rename() }
            onSelect(id)
            workspace.reveal(id)
        }
        .draggable(Dragged(kind: .session, id: id)) { DragChip(title: title, systemImage: symbol) }
        .contextMenu {
            Button("Rename…", action: rename)
            Button(row.count == 1 ? "Close" : "Close \(row.count) Sessions", action: close)
        }
        .help(ended ? "\(title) — ended" : title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(row.count == 1 ? "session" : "\(row.count) sessions")\(ended ? ", ended" : agent.map { ", agent \($0.rawValue)" } ?? "")")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { workspace.reveal(id) }
        .accessibilityAction(named: "Rename", rename)
        .accessibilityAction(named: "Close", close)
    }
}

/// A project under its host: a git repository's folder, or a folder kept by hand (a folder's icon, no git), the folder
/// of the tabs in it. Its branch and how many files
/// changed are at its right; a click opens and closes it, or opens a terminal in one that has no tab. Its menu is
/// the work to do there: a terminal, an editor, its changes, a page on a port its programs listen on.
private struct ProjectRowView: View {
    let project: Project
    let level: Int
    let closed: Bool
    let empty: Bool
    let pill: Namespace.ID
    let onToggle: () -> Void
    @Environment(Workspace.self) private var workspace
    @ViewState private var hovering = false

    var body: some View {
        let ports = workspace.ports(of: project), kept = workspace.pinned.contains(project.id)
        let inside = workspace.sessions.values.filter { workspace.project(of: $0) === project }
        let shell = inside.first { $0.editor == nil && !$0.showsFiles && $0.web == nil }
        HStack(spacing: 4) {
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                .rotationEffect(.degrees(closed || empty ? 0 : 90)).opacity(empty ? 0 : 1).frame(width: Theme.treeSlot)
            Image(systemName: project.isRepository ? "shippingbox" : "folder").font(Theme.chromeRegular).foregroundStyle(.secondary).frame(width: Theme.treeIcon)
                .accessibilityHidden(true)
            Text(project.name).font(Theme.body).lineLimit(1)
            Spacer(minLength: 4)
            if hovering {
                Menu { NewItems(project: project) } label: {
                    Image(systemName: "plus").font(.system(size: Theme.paneIcon)).foregroundStyle(.secondary)
                        .frame(width: Theme.paneButton, height: Theme.paneButton).contentShape(.circle)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("New tab in \(project.name): a terminal, an agent, an editor or files")
                .accessibilityLabel("New Tab in \(project.name)")
                .transition(Theme.arrival)
            } else {
                if let branch = project.branch {
                    Text(branch).font(Theme.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if project.changed > 0 { LineCount(added: project.added, removed: project.removed, files: project.changed).font(Theme.caption) }
            }
        }
        .modifier(Leaf(start: HomeLayout.inset(level), pill: HomeLayout.pillStart(level)) {
            HomeLayout.highlight(hovering: hovering, selected: false, pill: pill)
        })
        .animation(Theme.motion, value: hovering)
        .animation(Theme.motion, value: closed)
        .onHover { hovering = $0 }
        .onTapGesture { empty ? workspace.openTerminal(in: project) : onToggle() }
        .contextMenu {
            NewItems(project: project)
            Divider()
            if let any = shell ?? inside.first { Button("Review Changes") { workspace.review(any) }.disabled(project.changed == 0) }
            if let shell { ForEach(ports, id: \.self) { port in Button("Open Preview of localhost:\(port)") { workspace.preview(port, beside: shell) } } }
            Divider()
            Button(kept ? "Remove from Sidebar" : "Keep in Sidebar") { workspace.pin(project, !kept) }
        }
        .help("\(project.root)\(project.branch.map { " on \($0)" } ?? "")\(project.changed > 0 ? ", \(project.changed) files changed" : "")")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(project.name), project\(project.branch.map { ", branch \($0)" } ?? ""), \(project.changed) files changed")
        .accessibilityValue(empty ? "No tabs" : closed ? "Collapsed" : "Expanded")
        .accessibilityAddTraits(.isButton)
    }
}

/// The agents that need the user, over the hosts whatever host they are on: the tree is in the order of places, and
/// this is in the order of who waits. One asking is first, then those that stopped, the longest waiting first; each
/// says what its agent said. A click shows its pane, and coming to a pane takes it off the list (`Workspace.noticed`).
private struct NeedsYou: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let needing = workspace.needing
        if !needing.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Needs You").font(Theme.chromeStrong).foregroundStyle(.secondary)
                    .padding(.horizontal, Theme.cardInset - Theme.rowInset).frame(height: Theme.rowHeight * 0.7)
                ForEach(needing, id: \.id) { NeedRow(session: $0) }
                Rectangle().fill(.separator).frame(height: 1).padding(.horizontal, Theme.cardInset - Theme.rowInset).padding(.vertical, 6)
            }
            .transition(Theme.arrival)
        }
    }
}

private struct NeedRow: View {
    let session: TerminalSession
    @Environment(Workspace.self) private var workspace
    @ViewState private var hovering = false

    var body: some View {
        let title = workspace.label(of: session), key = workspace.key(ofSession: session.id)
        let host = key == Workspace.thisMac ? "This Mac" : workspace.name(of: key)
        let said = workspace.told[session.id]?.said ?? ""
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            AgentMark(agent: session.agent ?? .waiting, program: workspace.program(in: [session.id]), size: 10)
                .frame(width: Theme.treeIcon)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(Theme.bodyMedium).lineLimit(1)
                    Text(host).font(Theme.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if !said.isEmpty { Text(said).font(Theme.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.cardInset - Theme.rowInset)
        .padding(.vertical, 6)
        .background { if hovering { Capsule().fill(.fill.quaternary) } }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture { workspace.reveal(session.id) }
        .help("\(title) on \(host): \(said)")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) on \(host) needs you. \(said)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { workspace.reveal(session.id) }
    }
}

/// A session live on the host that is not open here: local hover state.
private struct LiveRowView: View {
    let row: LiveRow
    let level: Int
    let selected: Bool
    let pill: Namespace.ID
    @Environment(Workspace.self) private var workspace
    @ViewState private var hovering = false

    var body: some View {
        let live = row.session
        let title = row.title
        let note = live.clients > 0 ? "Open on another device" : "Left running on the host"
        HStack(spacing: 4) {
            Image(systemName: "rectangle.connected.to.line.below").font(Theme.chromeRegular).frame(width: Theme.treeIcon)
                .accessibilityHidden(true)
            Text(title).font(Theme.body).lineLimit(1)
            Spacer(minLength: 4)
            if live.created > 0 { // GNU screen does not say when
                Text(Date(timeIntervalSince1970: TimeInterval(live.created)), format: .relative(presentation: .numeric, unitsStyle: .narrow))
                    .font(Theme.chromeRegular).monospacedDigit().lineLimit(1)
                    .padding(.trailing, Theme.cardInset - Theme.rowInset - 4) // under the hosts' own details
            }
        }
        .foregroundStyle(.secondary) // not open here
        .modifier(Leaf(start: HomeLayout.inset(level) + Theme.treeSlot + 4, pill: HomeLayout.pillStart(level)) {
            HomeLayout.highlight(hovering: hovering, selected: selected, pill: pill)
        })
        .animation(Theme.motion, value: hovering)
        .onHover { hovering = $0 }
        .onTapGesture { workspace.join(row) }
        .contextMenu {
            Button("Open Here") { workspace.join(row) }
            Button("End Session", role: .destructive) { workspace.endLive(row) }
        }
        .help("\(note). Click to open it here too.")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(note.lowercased())")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { workspace.join(row) }
        .accessibilityAction(named: "End Session") { workspace.endLive(row) }
    }
}
