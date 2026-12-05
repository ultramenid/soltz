// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCore
import SwiftUI

/// A git repository's folder on a machine, This Mac or a host: what the sidebar groups a host's tabs by, as an agent
/// development environment's unit of work is a project and not a terminal. Found by asking git where each pane is;
/// one kept by hand stays listed with no tab in it (`Workspace.pinned`), and one kept by hand may be a folder in no
/// repository: it has no branch and no changes, and the panes in it are its own all the same (`keptFolder`).
@MainActor @Observable
final class Project: Identifiable {
    /// The workspace key of its machine (`Workspace.key(ofSession:)`).
    let host: String
    let root: String
    var branch: String?
    /// How many files differ from the last commit.
    var changed = 0
    /// Lines put in and taken out in the files git has since the last commit, as Zed counts them (`git diff --numstat`):
    /// a new file not yet added is in `changed` only.
    var added = 0
    var removed = 0
    /// Git has it: false for a folder kept by hand that is in no repository (or before git was first asked).
    var isRepository = false

    /// What git said of it (`Workspace.repository`).
    func take(_ found: Workspace.Found) {
        (branch, changed, added, removed, isRepository) = (found.branch, found.changed, found.lines.added, found.lines.removed, true)
    }

    nonisolated let id: String
    var name: String { (root as NSString).lastPathComponent }

    init(host: String, root: String) {
        (self.host, self.root, id) = (host, root, Self.id(host, root))
    }

    nonisolated static func id(_ host: String, _ root: String) -> String { host + "\0" + root }
}

/// What changed since the last commit as Zed shows it: lines put in and taken out, `+2.2k −251`, in git's colours;
/// the files' count where only new files changed (they have no lines in git yet). The font is the place's.
struct LineCount: View {
    let added: Int
    let removed: Int
    let files: Int

    var body: some View {
        Group {
            if added + removed > 0 {
                HStack(spacing: 3) {
                    if added > 0 { Text("+" + Self.short(added)).foregroundStyle(GitChange.added.color) }
                    if removed > 0 { Text("−" + Self.short(removed)).foregroundStyle(GitChange.deleted.color) }
                }
                .help("\(added) lines added and \(removed) removed since the last commit, in \(files) changed files")
            } else {
                Text("±\(files)").foregroundStyle(GitChange.modified.color).help("\(files) files changed since the last commit")
            }
        }
        .monospacedDigit()
    }

    /// A count in a row's room: `2154` is `2.2k`, `125000` is `125k` (the exact one is in the help).
    static func short(_ count: Int) -> String {
        count < 1000 ? "\(count)" : count < 100_000 ? String(format: "%.1fk", Double(count) / 1000).replacingOccurrences(of: ".0k", with: "k") : "\(count / 1000)k"
    }
}

extension Workspace {
    /// The project a pane is in.
    func project(of session: TerminalSession) -> Project? {
        session.project.flatMap { projects[Project.id(key(ofSession: session.id), $0)] }
    }

    /// A host's projects for the sidebar, by name: those its panes are in and those kept by hand.
    func projects(of key: String) -> [Project] {
        let inUse = Set(sessions.values.filter { self.key(ofSession: $0.id) == key }.compactMap { project(of: $0)?.id })
        return projects.values.filter { $0.host == key && (inUse.contains($0.id) || pinned.contains($0.id)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The ports this Mac's shells of a project listen on: a dev server an agent or the user started there.
    func ports(of project: Project) -> [Int] {
        Set(sessions.values.filter { self.project(of: $0) === project }.flatMap(\.ports)).sorted()
    }

    /// Asks git where `session` is, and what of it: its project, that project's branch and changed files, and for a
    /// shell of this Mac the ports its programs listen on. Asked when a pane gets the keys, when its agent stops and
    /// when the app comes to the front, and not twice within `cooldown`: a click in a pane is not a git run.
    func refreshProject(of session: TerminalSession, cooldown: Duration = .seconds(5)) {
        guard session.web == nil, session.editor != nil || !session.showsFiles, sessions[session.id] === session,
              session.projectAsked.map({ $0.duration(to: .now) >= cooldown }) ?? true else { return }
        session.projectAsked = .now
        if let editor = session.editor { Task { await editor.refresh() } } // what was written under it meanwhile
        let id = session.id, local = session.args == nil, host = key(ofSession: id)
        // Where the pane is: an editor's folder, the process in front of a local shell, else the shell's own word.
        guard let folder = session.editor?.root ?? (local ? session.front?.folder : nil) ?? session.cwd, !folder.isEmpty else { return }
        let git: GitRunner = local ? .local : .host { [weak self] in self?.sessions[id]?.coreSession }
        let tty = session.editor == nil ? session.tty : nil
        Task {
            let found = await Self.repository(git, at: folder)
            var ports: [Int] = []
            if let tty { ports = await Task.detached { Self.ports(onTTY: tty) }.value }
            guard sessions[id] === session else { return }
            if session.ports != ports { session.ports = ports }
            // In no repository, a pane is in the folder kept by hand that it is in, if any.
            guard let found else {
                let kept = keptFolder(folder, on: host)
                if session.project != kept { session.project = kept }
                return
            }
            let project = projects[Project.id(host, found.top)] ?? Project(host: host, root: found.top)
            projects[project.id] = project
            project.take(found)
            if session.project != found.top { session.project = found.top }
        }
    }

    /// Every pane's, and this Mac's projects kept by hand that have no pane to ask through.
    func refreshProjects(cooldown: Duration = .seconds(5)) {
        for session in sessions.values { refreshProject(of: session, cooldown: cooldown) }
        let inUse = Set(sessions.values.compactMap { project(of: $0)?.id })
        for project in projects.values where project.host == Self.thisMac && !inUse.contains(project.id) {
            Task { if let found = await Self.repository(.local, at: project.root) { project.take(found) } }
        }
    }

    /// The deepest project known on `host` (a pane's, or kept by hand) that `folder` is in: a new pane's until git says.
    func knownProject(_ folder: String, on host: String) -> String? {
        projects.values.filter { $0.host == host && (folder == $0.root || folder.hasPrefix($0.root == "/" ? "/" : $0.root + "/")) }
            .max { $0.root.count < $1.root.count }?.root
    }

    /// The deepest project kept by hand on `host` that `folder` is in.
    func keptFolder(_ folder: String, on host: String) -> String? {
        pinned.compactMap { projects[$0] }
            .filter { $0.host == host && (folder == $0.root || folder.hasPrefix($0.root == "/" ? "/" : $0.root + "/")) }
            .max { $0.root.count < $1.root.count }?.root
    }

    /// The repository `folder` is in, its branch and how many files changed. Nil where there is none, where git is
    /// not there, and for one whose own config names a filter: that is a program git would run (`GitRunner.safe`).
    typealias Found = (top: String, branch: String?, changed: Int, lines: (added: Int, removed: Int))

    nonisolated static func repository(_ git: GitRunner, at folder: String) async -> Found? {
        guard let top = await git.run(["rev-parse", "--show-toplevel"], folder)?.trimmingCharacters(in: .whitespacesAndNewlines), !top.isEmpty,
              await !git.namesFilter(in: top),
              let status = await git.run(["status", "--porcelain=v1", "-z", "--branch", "--untracked-files=all", "--ignore-submodules=all"], top) else { return nil }
        // None before the first commit: there is no HEAD to compare with.
        let numstat = await git.run(Self.numstat, top) ?? ""
        return (top, EditorPage.parseBranch(status), EditorPage.parseStatus(status, top: top).count, parseLines(numstat))
    }

    /// What `parseLines` reads: every file's lines changed since the last commit, with no program of the repository's run.
    nonisolated static let numstat = ["diff", "--numstat", "--no-ext-diff", "--no-textconv", "--ignore-submodules=all", "HEAD"]

    /// `git diff --numstat`: lines put in and taken out, each file a line `12\t3\tpath`; a binary file's are `-`.
    nonisolated static func parseLines(_ numstat: String) -> (added: Int, removed: Int) {
        numstat.split(separator: "\n").reduce(into: (added: 0, removed: 0)) { sum, line in
            let parts = line.split(separator: "\t", maxSplits: 2)
            guard parts.count == 3 else { return }
            sum.added += Int(parts[0]) ?? 0
            sum.removed += Int(parts[1]) ?? 0
        }
    }

    /// The TCP ports the processes of a terminal listen on, as the system's own `ps` and `lsof` say.
    nonisolated static func ports(onTTY tty: String) -> [Int] {
        let pids = run("/bin/ps", ["-t", tty.replacingOccurrences(of: "/dev/", with: ""), "-o", "pid="])
            .split(whereSeparator: \.isWhitespace).filter { Int($0) != nil }
        guard !pids.isEmpty else { return [] }
        return parsePorts(run("/usr/sbin/lsof", ["-nP", "-a", "-p", pids.joined(separator: ","), "-iTCP", "-sTCP:LISTEN", "-Fn"]))
    }

    /// `lsof -Fn`: a line `n*:3000` or `n127.0.0.1:5173` for each listening socket. A port the system gave out by
    /// itself (49152 and up) is no dev server's: an agent listens on one for its own tools, and a page on it is none.
    nonisolated static func parsePorts(_ output: String) -> [Int] {
        Set(output.split(separator: "\n").filter { $0.hasPrefix("n") }.compactMap { $0.split(separator: ":").last.flatMap { Int($0) } })
            .filter { $0 < 49152 }.sorted()
    }

    private nonisolated static func run(_ tool: String, _ arguments: [String]) -> String {
        let process = Process(), out = Pipe()
        (process.executableURL, process.arguments, process.standardOutput, process.standardError) = (URL(filePath: tool), arguments, out, FileHandle.nullDevice)
        guard (try? process.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Work in a project

    /// A new terminal in the project's folder: this Mac's, or a host's over a session it has connected, else over a
    /// new connection that starts there.
    func openTerminal(in project: Project) {
        if project.host == Self.thisMac { return _ = newLocalTerminal(in: project.root) }
        let shells = sessions.values.filter { key(ofSession: $0.id) == project.host && $0.args != nil && $0.editor == nil && !$0.showsFiles && !$0.ended }
        if let source = shells.first(where: { self.project(of: $0) === project }) ?? shells.first {
            duplicate(source, .tab, files: false, in: project.root)
        } else if let host = connections.first(where: { $0.id == project.host }) {
            connect(to: host, in: project.root)
        }
    }

    /// An agent stopped: what it changed is counted, and the editors on its machine read their files and git again.
    func agentStopped(in session: TerminalSession) {
        let host = key(ofSession: session.id)
        for other in sessions.values where other === session || other.editor != nil && key(ofSession: other.id) == host {
            refreshProject(of: other, cooldown: .zero)
        }
    }

    /// What an agent changed, beside it: the Changes tab of an editor on its project, one open already or a new one
    /// at the pane's right. The editor remembers whose changes it shows, for the comments sent back (`tell`).
    func review(_ session: TerminalSession) {
        let host = key(ofSession: session.id)
        if let project = session.project,
           let open = sessions.values.first(where: { $0.editor != nil && $0.project == project && key(ofSession: $0.id) == host }) {
            open.editor?.reviewed = session.id
            open.editor?.showChanges(true)
            return reveal(open.id)
        }
        activatePane(of: session.id)
        newEditorPane(.right, from: session, in: session.args == nil ? session.project : nil)
        activeSession?.editor?.reviewed = session.id
        activeSession?.editor?.showChanges(true)
    }

    /// A page on what listens on `port` of this Mac, beside the pane it was started in.
    func preview(_ port: Int, beside session: TerminalSession) {
        activatePane(of: session.id)
        _ = newWebPane(.right, url: URL(string: "http://localhost:\(port)"))
    }

    /// Types an editor's review comments to the agent they are for, as one paste and without Return: the pane it
    /// reviews for (`EditorPage.reviewed`), else a terminal of the same project with an agent in it. Only what
    /// prints goes: a file's name is a host's word.
    func tell(agentOf editor: TerminalSession, _ text: String) -> Bool {
        let host = key(ofSession: editor.id)
        let agent = editor.editor?.reviewed.flatMap { sessions[$0] } ?? sessions.values.first {
            $0 !== editor && $0.editor == nil && !$0.showsFiles && $0.web == nil && $0.project != nil && $0.project == editor.project
                && key(ofSession: $0.id) == host && ($0.agent != nil || $0.program != nil)
        }
        guard let agent, agent.editor == nil, !agent.ended else { return false }
        let plain = String(text.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0) })
        agent.send(Data(("\u{1B}[200~" + plain + "\u{1B}[201~").utf8))
        reveal(agent.id)
        return true
    }

    /// Keeps a project in the sidebar with no tab in it, or lets it go with its last tab.
    func pin(_ project: Project, _ on: Bool) {
        pinned.removeAll { $0 == project.id }
        if on { pinned.append(project.id) }
    }

    /// This Mac's Add Project: a folder picked, kept if git has it.
    func addProject() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.prompt) = (true, false, "Add Project")
        guard panel.runModal() == .OK, let folder = panel.url?.path(percentEncoded: false) else { return }
        Task { await addProject(at: folder) }
    }

    /// Files and folders of this Mac dropped on the sidebar (`FileDrop`): the project each is in, kept, as Add Project
    /// keeps one; a file stands for its folder. False when none is a folder or file of this Mac.
    @discardableResult
    func addProjects(_ urls: [URL]) -> Bool {
        let folders = urls.compactMap { url -> String? in
            guard url.isFileURL, let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory else { return nil }
            let path = url.standardizedFileURL.path(percentEncoded: false)
            return isDir ? path : (path as NSString).deletingLastPathComponent
        }
        guard !folders.isEmpty else { return false }
        Task { for folder in Set(folders).sorted() { await addProject(at: folder) } }
        return true
    }

    /// The repository `folder` is in, kept in the sidebar under This Mac; in none, the folder itself, a project with no
    /// git. By its real path, as a shell's and an editor's folder are known.
    private func addProject(at folder: String) async {
        let found = await Self.repository(.local, at: folder)
        guard let root = found?.top ?? Self.realPath(folder) else { return }
        let project = projects[Project.id(Self.thisMac, root)] ?? Project(host: Self.thisMac, root: root)
        if let found { project.take(found) }
        projects[project.id] = project
        pin(project, true)
        refreshProjects(cooldown: .zero) // the panes already in it go under it
    }

    /// A folder's path with its links resolved and no `/` at its end; nil for one that is not there.
    nonisolated static func realPath(_ folder: String) -> String? {
        guard let resolved = realpath(folder, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
