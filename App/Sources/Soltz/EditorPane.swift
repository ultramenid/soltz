// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CodeEditSourceEditor
import CodeEditTextView
import SoltzCore
import SoltzFilesUI
import SoltzLanguages
import SoltzTerminal
import SwiftUI

extension Workspace {
    /// A code editor on the folder of `source`: this Mac's for a local shell or none, else that host's, over a
    /// connection of its own as a files pane has (`duplicate(_:_:editor:)`). `folder` names this Mac's.
    @discardableResult
    func newEditorPane(_ placement: Placement = .tab, from source: TerminalSession?, in folder: String? = nil) -> TerminalSession? {
        if let source, source.args != nil {
            duplicate(source, placement, editor: true)
            return nil
        }
        let folder = folder ?? source?.editor?.root ?? source?.front?.folder ?? source?.cwd ?? NSHomeDirectory()
        // Called by its folder, as a files pane is (`label(of:)` names a shell's by its title).
        let session = TerminalSession(title: fileName(folder), font: font)
        session.filesPath = folder
        showEditor(in: session)
        add(session, placement)
        return session
    }

    /// Files and folders of this Mac dropped from Finder (`FileDrop`, `PaneDrop`): a folder is an editor on it, files
    /// an editor on their folder with them open, one editor a folder. Placed as one would be from "+", each new pane
    /// beside the last.
    @discardableResult
    func openDropped(_ urls: [URL], _ placement: Placement) -> Bool {
        var folders: [String] = [], files: [String: [String]] = [:]
        for url in urls where url.isFileURL {
            let path = url.standardizedFileURL.path(percentEncoded: false)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            if isDir.boolValue { folders.append(path) } else { files[(path as NSString).deletingLastPathComponent, default: []].append(path) }
        }
        let opened = folders.map { ($0, [String]()) } + files.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        for (folder, paths) in opened {
            guard let page = newEditorPane(placement, from: nil, in: folder)?.editor else { continue }
            for path in paths { page.open(path, keep: true) }
        }
        return !opened.isEmpty
    }

    /// A host's files from its files pane ("Edit With" › Soltz Editor), in an editor of that host: one open already on a
    /// folder they are in, else a new one beside the pane, on the folder it shows.
    func edit(_ paths: [String], from files: TerminalSession) {
        guard !paths.isEmpty else { return }
        let open = sessions.values.first { other in
            guard let page = other.editor, other.args != nil, other.hostID == files.hostID, !other.ended else { return false }
            return paths.allSatisfy { $0.hasPrefix(page.root.hasSuffix("/") ? page.root : page.root + "/") }
        }
        guard let open, let page = open.editor else {
            return duplicate(files, .right, editor: true, in: files.filesPath, opening: paths)
        }
        for path in paths { page.open(path, keep: true) }
        reveal(open.id)
    }

    /// `session` shows a code editor on its `filesPath`: this Mac's files and git, or (with `args`) its host's.
    func showEditor(in session: TerminalSession) {
        let id = session.id
        let local = session.args == nil
        let page = EditorPage(root: session.filesPath, font: font,
                              files: { [weak self] in local ? self?.localFiles : self?.sessions[id].map { self?.fileProvider(for: $0.id) } ?? nil },
                              git: local ? .local : .host { [weak self] in self?.sessions[id]?.coreSession })
        page.send = { [weak self] text in self?.sessions[id].map { self?.tell(agentOf: $0, text) ?? false } ?? false }
        page.switched = { [weak self] in self?.sessions[id].map { self?.refreshProject(of: $0, cooldown: .zero) } }
        session.show(editor: page)
        if local { page.start() }
    }

    /// Closing these sessions loses no edit unasked: true when none has one unsaved, or the user lets them go.
    func letsUnsavedGo(_ ids: [String]) -> Bool {
        EditorPage.letsGo(ids.compactMap { sessions[$0]?.editor }.flatMap(\.unsaved))
    }
}

extension EditorPage {
    /// A file to save was changed on disk since it was read. Cancel is the default: nothing is lost by it.
    static func asksAboutDisk(_ path: String) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = "“\(fileName(path))” Changed on Disk"
        alert.informativeText = "It was changed outside the editor since you opened it, by an agent perhaps. Saving replaces that with your text; reloading replaces your text with that."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Overwrite").hasDestructiveAction = true
        alert.addButton(withTitle: "Reload").hasDestructiveAction = true
        return alert.runModal()
    }

    /// True when `unsaved` is empty, or the user lets those files' edits go.
    static func letsGo(_ unsaved: [String]) -> Bool {
        guard !unsaved.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = unsaved.count == 1 ? "Close Without Saving “\(fileName(unsaved[0]))”?" : "Close Without Saving \(unsaved.count) Files?"
        alert.informativeText = "Your changes will be lost."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// The last part of a path: a file's or a folder's own name.
private func fileName(_ path: String) -> String { (path as NSString).lastPathComponent }

/// How the editor asks git: this Mac's own, or the host's over the editor's connection. Nil when there is no git
/// there or the folder is in no repository.
struct GitRunner {
    let run: @MainActor ([String], String) async -> String?

    /// The first git of this Mac that is there: /usr/bin/git without Command Line Tools asks to install them.
    static let local = GitRunner { args, folder in
        let candidates = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git",
                          "/Applications/Xcode.app/Contents/Developer/usr/bin/git"]
        guard let git = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        return await Task.detached {
            let process = Process(), out = Pipe()
            process.executableURL = URL(filePath: git)
            process.arguments = GitRunner.safe + ["-C", folder] + args
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
        }.value
    }

    /// Over `session`, each word single-quoted: a name from the host reaches its shell as a word, never as a command.
    static func host(_ session: @escaping @MainActor () -> Session?) -> GitRunner {
        GitRunner { args, folder in
            guard let session = session() else { return nil }
            let line = (["git"] + Self.safe + ["-C", folder] + args).map(Self.quoted).joined(separator: " ")
            guard let ran = try? await session.run(command: line, timeoutSecs: 15), ran.code == 0, !ran.truncated else { return nil }
            return ran.stdout
        }
    }

    /// A folder's own `.git/config` may name a program git runs on every status (a file system monitor): a repository
    /// copied in whole brings its config. It does not run for the editor, and a diff runs no external diff or textconv
    /// (`loadDiff`).
    /// A repository whose own config names a filter is not asked at all (`refreshGit`): git would run it.
    /// Nor does git take a lock to write the index as it reads, run a hook, or go into submodules.
    static let safe = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "submodule.recurse=false"]

    /// Whether the repository's own config (its `config`, `config.worktree` or a file they include) names a filter,
    /// a program git runs on status and diff. This user's and the system's (Git LFS's) are theirs, and run as in any git.
    func namesFilter(in top: String) async -> Bool {
        // None found, or a git before 2.26 (a host's) that has no `--show-scope`: then its own config alone is read.
        guard let found = await run(["config", "--show-scope", "--includes", "--get-regexp", "^filter\\."], top) else {
            return await run(["config", "--local", "--includes", "--get-regexp", "^filter\\."], top)?.isEmpty == false
        }
        return found.split(separator: "\n").contains { !$0.hasPrefix("global\t") && !$0.hasPrefix("system\t") }
    }

    static func quoted(_ word: String) -> String { "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

/// What git says of a file against the last commit.
enum GitChange: Equatable {
    case modified, added, deleted, conflict

    var letter: String { switch self { case .modified: "M"; case .added: "A"; case .deleted: "D"; case .conflict: "!" } }
    /// Which a folder shows of those under it, the lowest first, as Zed's `GitSummary` (`EditorPage.change(of:)`).
    var rank: Int { switch self { case .conflict: 0; case .deleted: 1; case .modified: 2; case .added: 3 } }
    /// Zed's One Dark and One Light colours for each: a name in the tree reads as changed at a glance.
    var color: Color {
        switch self {
        case .added: Self.color(0xA1C181, 0x669F59)
        case .modified: Self.color(0xDEC184, 0xA48819)
        case .deleted: Self.color(0xD07277, 0xD36151)
        case .conflict: Self.color(0xE0AF68, 0xC0590E)
        }
    }

    /// What git leaves out: Zed's `status.ignored`.
    static let ignored = color(0x878A98, 0x7E8086)

    private static func color(_ dark: UInt32, _ light: UInt32) -> Color {
        func rgb(_ value: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light) })
    }
}

/// A file open in the editor: its text, whether that differs from what was saved, and its own undo and place.
@MainActor @Observable
final class OpenFile {
    let path: String
    @ObservationIgnored let text: NSTextStorage
    @ObservationIgnored let language: CodeLanguage
    @ObservationIgnored let undo = CEUndoManager()
    /// Its cursors and scroll, kept for when it is shown again. Not observed: the editor writes it as it scrolls, and
    /// nothing is drawn again for it (written from the editor's scroll notification, an observed one crashed in
    /// Observation's tracking).
    @ObservationIgnored var state = SourceEditorState()
    /// Its text view while it is in sight, for the keys.
    @ObservationIgnored weak var view: TextView?
    @ObservationIgnored weak var controller: TextViewController?
    /// The line to go to once it is in sight (a search's hit), from 1.
    @ObservationIgnored var landing: Int?
    /// The text as it was read or saved last: what is on disk, unless another hand wrote there since.
    @ObservationIgnored var disk: String
    /// The text is being put there from disk, which is no edit of the user's.
    @ObservationIgnored var loading = false
    var dirty = false
    /// A Markdown file shown as it reads, not as it is written (⇧⌘V).
    var previewed = false
    var isMarkdown: Bool { language.id == .markdown }
    /// Prose wraps at the pane's edge and code keeps its lines, as Zed and VS Code have them, until the pane says.
    var wrapsItself: Bool { [.markdown, .plainText].contains(language.id) }
    /// A text with no file yet (`EditorPage.newFile`): its path is a name only, which no file's is.
    var untitled: Bool { !path.hasPrefix("/") }

    init(path: String, text: String) {
        self.path = path
        self.text = NSTextStorage(string: text)
        disk = text
        language = CodeLanguage.detect(fileName: fileName(path))
    }

    /// The disk's text in place of the one here: through the text view while there is one, which keeps its cursors
    /// in the text, and can be undone.
    func take(_ text: String) {
        loading = true
        defer { loading = false }
        let all = NSRange(location: 0, length: self.text.length)
        if let view { view.replaceCharacters(in: all, with: text) } else { self.text.replaceCharacters(in: all, with: text) }
        (disk, dirty) = (text, false)
    }
}

/// A folder in a pane: its files as a tree, those opened in the code editor, and what git says changed. Files are
/// read and written through the pane's file provider: this Mac's, or the host's over SFTP.
@MainActor @Observable
final class EditorPage {
    private(set) var root: String
    private(set) var listed: [String: [FileEntry]] = [:]
    var expanded: Set<String> = []
    private(set) var open: [String: OpenFile] = [:]
    /// The open files in the order of their tabs.
    private(set) var tabs: [String] = []
    /// The tab the next file opened by one click takes: a file only looked at is not kept, as Zed's and VS Code's
    /// preview tab is not. Typing in it, or a second click, keeps it.
    private(set) var passing: String?
    private(set) var current: String?
    /// The files in sight, side by side from the left: the editor's own panes, as an editor's splits are. One is the
    /// usual; `current` is the one with the keys. A file is in one at most: its text has one view.
    private(set) var columns: [String] = []
    /// The files shown, the last one last: closing a tab shows the one used before it.
    @ObservationIgnored private var used: [String] = []
    var showsTree = true
    /// Every changed file's diff in place of the file shown (the Changes tab).
    private(set) var showsChanges = false
    /// The Find view in place of the file shown, and what it looks for and found: kept while it is out of sight.
    fileprivate(set) var showsFind = false
    var finding = EditorFind()
    /// Lines wrap at the pane's edge. Nil is each file's own way (`OpenFile.wrapsItself`); ⌥Z says for the pane.
    var wraps: Bool?
    /// By absolute path; nil when the folder is in no repository, or git is not there to ask.
    private(set) var changes: [String: GitChange]?
    /// Lines put in and taken out since the last commit (`Workspace.parseLines`), as the sidebar's project has them.
    private(set) var lines = (added: 0, removed: 0)
    /// What git leaves out (`.gitignore`), by absolute path: a folder by itself, not each file in it.
    private(set) var ignored: Set<String> = []
    /// The branch checked out; nil with no repository, or a commit checked out by itself.
    private(set) var branch: String?
    /// Each changed file's diff against its last commit, as saved, read when its place in the Changes tab is seen.
    private(set) var diffs: [String: FileDiff] = [:]
    /// What went wrong last, said in the pane until the next thing works.
    var problem: String?
    /// The terminal's, and Settings' changes of it (`Workspace.font`).
    var font: TerminalFont
    @ObservationIgnored private let files: () -> (any FileProvider)?
    @ObservationIgnored private let git: GitRunner
    @ObservationIgnored private var top: String?
    /// The pane whose agent's changes this editor shows (`Workspace.review`), and what is said to it of them: each
    /// comment on a line of a changed file's new text, sent as one paste (`send`, `Workspace.tell`).
    @ObservationIgnored var reviewed: String?
    var comments: [ReviewComment] = []
    @ObservationIgnored var send: ((String) -> Bool)?
    /// Another branch was checked out here (`switchBranch`): the sidebar's project has it to read.
    @ObservationIgnored var switched: (() -> Void)?
    /// Last time's tabs and the one shown, opened once the folder is read (`start`; workspace.json).
    @ObservationIgnored var reopening: (tabs: [String], shown: String?) = ([], nil)
    @ObservationIgnored private var restoring = false
    /// A file was shown by the user and its text view is not made yet: it takes the keys when it is.
    @ObservationIgnored fileprivate var claims = false
    @ObservationIgnored private var started = false
    /// What is looked for from the bar (⌘P): nil while nothing is.
    var search: EditorSearch?
    /// The folder's files by their paths in it, as git lists them, for the search.
    @ObservationIgnored private var names: [String] = []
    /// The name typed for a text with no file yet (⌘S on it); nil while none is asked.
    var naming: String?

    /// What a file larger than this is refused for: the editor holds it whole.
    static let largest = 4 << 20

    init(root: String, font: TerminalFont, files: @escaping () -> (any FileProvider)?, git: GitRunner) {
        self.root = root
        self.font = font
        self.files = files
        self.git = git
    }

    /// The paths opened and not saved since they changed.
    var unsaved: [String] { open.values.filter(\.dirty).map(\.path).sorted() }

    /// Lists the folder, resolved (git names it by its real path), and asks git; once, when there are files to read:
    /// at once on this Mac, once connected on a host.
    func start() {
        guard !started, let provider = files() else { return }
        started = true
        Task {
            do {
                if root.isEmpty { root = try await provider.home() }
                root = (try? await provider.realpath(root)) ?? root
                try await list(root)
            } catch {
                problem = error.localizedDescription
            }
            // The files that were open when the app was left, in their tabs, quietly: the keys stay where they are.
            let last = reopening
            (reopening, restoring) = (([], nil), true)
            for path in last.tabs { await read(path, keep: true, beside: false) }
            if let shown = last.shown, open[shown] != nil { show(shown) }
            (restoring, problem) = (false, last.tabs.isEmpty ? problem : nil)
            await refreshGit()
        }
    }

    /// The tree as rows: the folder's entries, and those of each folder open in it, folders first.
    var rows: [(entry: FileEntry, depth: Int)] {
        var rows: [(FileEntry, Int)] = []
        func walk(_ folder: String, _ depth: Int) {
            for entry in listed[folder] ?? [] {
                rows.append((entry, depth))
                if entry.isDir && expanded.contains(entry.path) { walk(entry.path, depth + 1) }
            }
        }
        walk(root, 0)
        return rows
    }

    private func list(_ folder: String) async throws {
        guard let provider = files() else { return }
        let hidden: Set<String> = [".git", ".DS_Store"]
        listed[folder] = try await provider.list(folder).filter { !hidden.contains($0.name) }.sorted {
            $0.isDir != $1.isDir ? $0.isDir : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func toggle(_ folder: FileEntry) {
        if expanded.remove(folder.path) != nil { return }
        expanded.insert(folder.path)
        guard listed[folder.path] == nil else { return }
        Task {
            do { try await list(folder.path) } catch { problem = error.localizedDescription }
        }
    }

    /// Opens a file in the editor; one already open keeps its unsaved text. Binary files and text not in UTF-8 are
    /// refused: writing them back would change them. It is kept with `keep`, else only looked at (`passing`).
    /// With `beside` it is shown beside the file with the keys, not in its place.
    func open(_ entry: FileEntry, keep: Bool = false, beside: Bool = false) { open(entry.path, keep: keep, beside: beside) }

    func open(_ path: String, keep: Bool = false, beside: Bool = false) {
        if open[path] != nil {
            if keep { self.keep(path) }
            return show(path, beside: beside)
        }
        Task { await read(path, keep: keep, beside: beside) }
    }

    /// A file's text as it is on disk now; nil for what is not text in UTF-8.
    private func text(at path: String) async throws -> String? {
        guard let provider = files() else { return nil }
        let data = try await provider.read(path, maxBytes: Self.largest)
        return data.prefix(8192).contains(0) ? nil : String(data: data, encoding: .utf8)
    }

    private func read(_ path: String, keep: Bool, beside: Bool) async {
        do {
            guard let text = try await text(at: path) else {
                if files() != nil { problem = "“\(fileName(path))” isn’t text in UTF-8, so it isn’t opened here." }
                return
            }
            guard open[path] == nil else { return show(path, beside: beside) } // asked for twice before it was read
            open[path] = OpenFile(path: path, text: text)
            // In the place of the file only looked at, else after the one shown.
            if !beside, let old = passing, open[old]?.dirty != true, tabs.contains(old) {
                put(path, inPlaceOf: old)
            } else {
                tabs.insert(path, at: current.flatMap(tabs.firstIndex(of:)).map { $0 + 1 } ?? tabs.count)
            }
            passing = keep || beside ? nil : path
            show(path, beside: beside)
        } catch {
            problem = error.localizedDescription
        }
    }

    /// `path`, open already, has the tab of `old` and its place in sight; `old` is open no more.
    private func put(_ path: String, inPlaceOf old: String) {
        guard let index = tabs.firstIndex(of: old) else { return }
        tabs[index] = path
        open[old] = nil
        used.removeAll { $0 == old }
        if let column = columns.firstIndex(of: old) { columns[column] = path }
        if current == old { current = path }
        if passing == old { passing = nil }
    }

    /// A new text with no file yet, plain, in a tab of its own (the strip's "+", New File): ⌘S asks its name.
    func newFile(beside: Bool = false) {
        let path = (1...).lazy.map { "Untitled-\($0)" }.first { self.open[$0] == nil } ?? "Untitled"
        open[path] = OpenFile(path: path, text: "")
        tabs.insert(path, at: current.flatMap(tabs.firstIndex(of:)).map { $0 + 1 } ?? tabs.count)
        show(path, beside: beside)
    }

    /// Whether `name` can be a new file's in the folder: its parts plain names, none of them a way out of it.
    nonisolated static func isNewName(_ name: String) -> Bool {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && !part.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
        }
    }

    /// The text with no file is saved as `name` in the folder: a new file only, never over one that is there.
    func saveNew(as name: String) async {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard let old = current, let file = open[old], file.untitled, let provider = files() else { return }
        guard Self.isNewName(name) else { return problem = "“\(name)” can’t be a file’s name here." }
        let path = root + "/" + name
        do {
            guard try await provider.stat(path) == nil, open[path] == nil else { return problem = "“\(name)” is there already." }
            try await provider.createFile(path)
        } catch {
            return problem = "“\(name)” couldn’t be made: \(error.localizedDescription)"
        }
        // The same text under its name, with that name's language; not saved yet, which `save` does as for any file.
        let named = OpenFile(path: path, text: file.text.string)
        (named.disk, named.dirty) = ("", true)
        open[path] = named
        put(path, inPlaceOf: old)
        naming = nil
        let folder = (path as NSString).deletingLastPathComponent
        if listed[folder] != nil { try? await list(folder) }
        show(path)
        save()
    }

    /// What changed outside the editor, an agent's work mostly: the folders listed, each open file's text, git's
    /// word. A file with no edit of the user's takes the disk's text; one with edits keeps them, and saving it asks
    /// first (`save`). Asked when the pane gets the keys, when an agent on its machine stops and when the app comes
    /// to the front (`Workspace.refreshProject`).
    func refresh() async {
        guard started else { return }
        for folder in listed.keys { try? await list(folder) }
        for file in open.values where !file.dirty && !file.untitled {
            if let text = try? await text(at: file.path), text != file.disk, !file.dirty { file.take(text) }
        }
        await refreshGit()
    }

    /// A tab dragged over another takes its place.
    func move(_ path: String, to other: String) {
        guard path != other, let from = tabs.firstIndex(of: path), let to = tabs.firstIndex(of: other) else { return }
        tabs.move(fromOffsets: [from], toOffset: to > from ? to + 1 : to)
    }

    /// Shows an open file, and gives it the keys: where it is in sight already, else in the place of the file that
    /// has them, or with `beside` in a column of its own at that one's right.
    func show(_ path: String, beside: Bool = false) {
        guard open[path] != nil else { return }
        problem = nil
        (showsChanges, showsFind) = (false, false)
        if !columns.contains(path) {
            let at = current.flatMap(columns.firstIndex(of:))
            if let at, beside { columns.insert(path, at: at + 1) } else if let at { columns[at] = path } else { columns = [path] }
        }
        attend(path)
        guard !restoring else { return }
        claims = true
        DispatchQueue.main.async { [weak self] in self?.focus() }
    }

    /// The file in sight that has the keys now: shown, or clicked in.
    func attend(_ path: String) {
        guard columns.contains(path) else { return }
        if current != path { current = path }
        used.removeAll { $0 == path }
        used.append(path)
    }

    /// The file alone again, the others out of sight in their tabs.
    func alone(_ path: String) {
        guard open[path] != nil else { return }
        columns = [path]
        show(path)
    }

    /// The file is no longer one only looked at: the next one opened gets a tab of its own.
    func keep(_ path: String) { if passing == path { passing = nil } }

    /// Closes a file's tab, asking first about edits not saved; the tab used before it shows.
    func close(_ path: String) {
        guard let file = open[path], !file.dirty || Self.letsGo([path]) else { return }
        open[path] = nil
        tabs.removeAll { $0 == path }
        used.removeAll { $0 == path }
        keep(path)
        columns.removeAll { $0 == path }
        guard current == path else { return }
        // The keys go to a file still in sight, else the tab used before shows.
        current = nil
        if let next = columns.last ?? used.last { show(next) }
    }

    /// The tab after the one shown, or before it, round the strip.
    func step(_ offset: Int) {
        guard !tabs.isEmpty else { return }
        let index = current.flatMap(tabs.firstIndex(of:)) ?? 0
        show(tabs[(index + offset + tabs.count) % tabs.count])
    }

    /// Whether the file shown wraps its lines.
    var wrapsNow: Bool { wraps ?? current.flatMap { open[$0] }?.wrapsItself ?? false }

    /// The editor's own keys, before the menus have them: ⌥Z wraps lines or not, ⇧⌘V shows a Markdown file as it
    /// reads, ⌥⌘ with an arrow goes to the tab on that side (Zed's and VS Code's keys for each), ⌘\ puts the file
    /// used before this one beside it and ⇧⌘\ shows this one alone, ⌘P opens a file by its name, ⇧⌘F finds text in the
    /// folder's files, and ⌘D in the text
    /// selects the next place the selected text is (a split of the pane from everywhere else).
    func takes(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags.subtracting(.shift) == .command, event.keyCode == 42, let current, !showsChanges { // the key of \ and |
            if flags.contains(.shift) { alone(current) } else if let other = used.last(where: { !columns.contains($0) }) { show(other, beside: true) }
        } else if flags == .option, key == "z", current != nil, !showsChanges {
            wraps = !wrapsNow
        } else if flags == [.command, .shift], key == "v", let file = current.flatMap({ open[$0] }), file.isMarkdown, !showsChanges {
            file.previewed.toggle()
        } else if flags == .command, key == "p" {
            beginSearch()
        } else if flags == [.command, .shift], key == "f" {
            beginFind()
        } else if flags == .command, key == "d", showsFile, let view = current.flatMap({ open[$0] })?.view, view.window?.firstResponder === view {
            // ⌘D: the word at the cursor, then the next place the same text is, each one more cursor to type at.
            let ranges = Self.selectingNext(in: view.textStorage.string as NSString, view.selectionManager.textSelections.map(\.range))
            view.selectionManager.setSelectedRanges(ranges)
            if let last = ranges.last { view.scrollToRange(last, center: false) }
            view.needsDisplay = true
        } else if flags == [.command, .option], event.specialKey == .leftArrow || event.specialKey == .rightArrow, !tabs.isEmpty {
            step(event.specialKey == .leftArrow ? -1 : 1)
        } else {
            return false
        }
        return true
    }

    /// The selections after ⌘D: a cursor takes the word it is in or after; with text selected, the next place the
    /// last selection's text is, round the end to the start, is selected too. Unchanged when there is no other.
    nonisolated static func selectingNext(in text: NSString, _ selected: [NSRange]) -> [NSRange] {
        guard let last = selected.max(by: { $0.location < $1.location }) else { return selected }
        if selected.contains(where: { $0.length == 0 }) {
            let word = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
            func inWord(_ index: Int) -> Bool { index >= 0 && index < text.length && UnicodeScalar(text.character(at: index)).map(word.contains) == true }
            return selected.map { range in
                guard range.length == 0 else { return range }
                var start = range.location, end = range.location
                while inWord(start - 1) { start -= 1 }
                while inWord(end) { end += 1 }
                return NSRange(location: start, length: end - start)
            }
        }
        let needle = text.substring(with: last)
        var from = NSMaxRange(last), wrapped = false
        while true {
            let found = text.range(of: needle, options: [], range: NSRange(location: from, length: text.length - from))
            if found.location == NSNotFound {
                if wrapped { return selected }
                (from, wrapped) = (0, true)
            } else if selected.contains(where: { NSIntersectionRange($0, found).length > 0 }) {
                if wrapped, found.location >= last.location { return selected }
                from = NSMaxRange(found)
            } else {
                return selected + [found]
            }
        }
    }

    /// ⌘S: the file shown, written over the one it was read from. On this Mac it is written in place, so it keeps its
    /// permissions and stays the file a link points to; a host's is truncated and written by SFTP.
    func save() {
        guard let path = current, let file = open[path], let provider = files() else { return }
        // A text with no file yet is asked its name first, in the bar (`saveNew`).
        guard !file.untitled else { return naming = naming ?? "" }
        let mine = file.text.string, data = Data(mine.utf8)
        Task {
            // What is on disk is not what was read: another hand wrote there since, an agent's most likely.
            if let theirs = try? await text(at: path), theirs != file.disk, theirs != mine {
                switch Self.asksAboutDisk(path) {
                case .alertSecondButtonReturn: break // Overwrite
                case .alertThirdButtonReturn: return file.take(theirs)
                default: return
                }
            }
            do {
                if provider.isLocal {
                    try await Task.detached {
                        let handle = try FileHandle(forWritingTo: URL(filePath: path))
                        defer { try? handle.close() }
                        try handle.truncate(atOffset: 0)
                        try handle.write(contentsOf: data)
                    }.value
                } else {
                    try await provider.write(path, data)
                }
                (file.disk, file.dirty) = (mine, file.text.string != mine)
                problem = nil
            } catch {
                problem = "“\(fileName(path))” couldn’t be saved: \(error.localizedDescription)"
            }
            await refreshGit()
        }
    }

    func focus() {
        guard let view = current.flatMap({ open[$0] })?.view, view.window != nil else { return }
        claims = false
        view.window?.makeFirstResponder(view)
    }

    // MARK: - Git

    /// Which files changed since the last commit, and the shown file's diff when it is asked for.
    func refreshGit() async {
        if top == nil {
            let found = await git.run(["rev-parse", "--show-toplevel"], root)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // A filter the repository's own config names is a program git runs on status and diff (`GitRunner.safe`):
            // such a folder is not asked at all.
            let filtered = found.isEmpty ? false : await git.namesFilter(in: found)
            top = filtered ? "" : found
        }
        guard let top, !top.isEmpty, let status = await git.run(["status", "--porcelain=v1", "-z", "--branch", "--untracked-files=all", "--ignore-submodules=all"], top) else {
            (changes, branch, ignored) = (nil, nil, [])
            return
        }
        changes = Self.parseStatus(status, top: top)
        branch = Self.parseBranch(status)
        lines = Workspace.parseLines(await git.run(Workspace.numstat, top) ?? "")
        let left = await git.run(["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"], top) ?? ""
        ignored = Set(left.split(separator: "\0").map { top + "/" + $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) })
        diffs = [:]
    }

    /// `git status --porcelain=v1 -z`: `XY path`, NUL after each, and a rename's old path as one more. Both sides
    /// changed (`UU`, `AA`, `DD`, or one side `U`) is a conflict.
    nonisolated static func parseStatus(_ status: String, top: String) -> [String: GitChange] {
        var changes: [String: GitChange] = [:]
        var fields = status.split(separator: "\0", omittingEmptySubsequences: true).makeIterator()
        while let field = fields.next() {
            guard field.count > 3, !field.hasPrefix("## ") else { continue }
            let code = Array(field.prefix(2)), path = top + "/" + field.dropFirst(3)
            if code.contains("R") || code.contains("C") { _ = fields.next() }
            changes[path] = code.contains("U") || code == ["A", "A"] || code == ["D", "D"] ? .conflict
                : code.contains("?") || code.contains("A") ? .added : code.contains("D") ? .deleted : .modified
        }
        return changes
    }

    /// `--branch`'s first field: `## main...origin/main [ahead 1]`, `## No commits yet on main`, or
    /// `## HEAD (no branch)` for a commit checked out by itself.
    nonisolated static func parseBranch(_ status: String) -> String? {
        guard let head = status.split(separator: "\0").first, head.hasPrefix("## ") else { return nil }
        var name = head.dropFirst(3)
        if name.hasPrefix("No commits yet on ") { name = name.dropFirst("No commits yet on ".count) }
        name = name.prefix { $0 != " " }
        if let dots = name.range(of: "...") { name = name[..<dots.lowerBound] }
        return name.isEmpty || name == "HEAD" ? nil : String(name)
    }

    /// `git branch --format=%(refname:short)`: the repository's own branches. A commit checked out by itself is listed
    /// in brackets and is none, and neither is a name with a dash first, which git would read as an option.
    nonisolated static func parseBranches(_ listed: String) -> [String] {
        listed.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("(") && !$0.hasPrefix("-") }
    }

    /// The branches as a menu at the pointer (the bar's branch), the one checked out ticked: another chosen is checked out.
    // shortcut: the repository's own branches only; a remote's is checked out in a terminal first.
    func askBranch() {
        Task {
            guard let top, !top.isEmpty else { return }
            let names = Self.parseBranches(await git.run(["branch", "--format=%(refname:short)"], top) ?? "")
            let menu = NSMenu()
            menu.autoenablesItems = false
            for name in names {
                let action = MenuAction { [weak self] in Task { await self?.switchBranch(to: name) } }
                let item = NSMenuItem(title: name, action: #selector(MenuAction.run), keyEquivalent: "")
                (item.target, item.representedObject) = (action, action) // the item keeps it: a target is not retained
                item.state = name == branch ? .on : .off
                menu.addItem(item)
            }
            if names.isEmpty { menu.addItem(withTitle: "No Branches", action: nil, keyEquivalent: "").isEnabled = false }
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    /// Checks `name` out, as `git checkout` of a branch does: what is changed and not committed comes along, and where
    /// it would be written over git changes nothing, which is said. The folders, the open files and git's word are
    /// read again (`refresh`): a file with edits keeps them, and ⌘S asks before it writes over the branch's.
    func switchBranch(to name: String) async {
        guard let top, !top.isEmpty, name != branch, Self.parseBranches(name) == [name] else { return }
        let done = await git.run(["checkout", name, "--"], top) != nil
        problem = done ? nil : "Git didn’t switch to “\(name)”: commit or stash what it would write over, perhaps."
        await refresh()
        if done { switched?() }
    }

    /// A file's change; a folder's is the most telling of those under it (a conflict, else a file taken
    /// out, else an edit, else a new file), as Zed's project panel has it.
    func change(of entry: FileEntry) -> GitChange? {
        guard let changes else { return nil }
        if !entry.isDir { return changes[entry.path] }
        let prefix = entry.path + "/"
        var found: GitChange?
        for (path, change) in changes where path.hasPrefix(prefix) {
            if change == .conflict { return .conflict }
            if found.map({ change.rank < $0.rank }) ?? true { found = change }
        }
        return found
    }

    /// Whether git leaves it out: it, or a folder it is in, is ignored.
    func isIgnored(_ entry: FileEntry) -> Bool {
        guard !ignored.isEmpty else { return false }
        var path = entry.path
        while path.count > root.count {
            if ignored.contains(path) { return true }
            path = (path as NSString).deletingLastPathComponent
        }
        return false
    }

    /// The Changes tab: what git says now, each changed file's diff read as its place comes in sight.
    func showChanges(_ on: Bool) {
        showsChanges = on
        guard on else { return }
        showsFind = false
        Task { await refreshGit() }
    }

    /// A changed file's diff against its last commit, as saved, the whole file in it so that more of it can be shown
    /// (`reveal`). A file git does not have yet is all added.
    func loadDiff(_ path: String) async {
        guard diffs[path] == nil, let top, !top.isEmpty, path.hasPrefix(top + "/") else { return }
        let relative = String(path.dropFirst(top.count + 1))
        let text = await git.run(["diff", "--no-color", "--no-ext-diff", "--no-textconv", "-U\(FileDiff.whole)", "HEAD", "--", relative], top) ?? ""
        var diff = FileDiff.parse(text)
        if diff.rows.isEmpty, changes?[path] == .added, let data = try? await files()?.read(path, maxBytes: Self.largest),
           !data.prefix(8192).contains(0), let text = String(data: data, encoding: .utf8) {
            diff = FileDiff(added: text)
        }
        let language = CodeLanguage.detect(fileName: fileName(path)), plain = diff
        diffs[path] = await Task.detached { plain.coloured(as: language) }.value
    }

    /// Shows `FileDiff.step` more lines of the file above or below a row of its diff.
    func reveal(_ path: String, beside row: Int, above: Bool) {
        guard let count = diffs[path]?.rows.count else { return }
        let range = above ? max(0, row - FileDiff.step)..<row : min(count, row + 1)..<min(count, row + 1 + FileDiff.step)
        diffs[path]?.shown.insert(integersIn: range)
    }
}

/// What the user says of a line of a changed file's new text, for the agent that changed it.
struct ReviewComment: Identifiable, Equatable {
    let id = UUID()
    let path: String
    /// The line's index in the new text.
    let line: Int
    var text = ""
}

extension EditorPage {
    /// A comment on a line, begun; one is enough for a line.
    func comment(on path: String, line: Int) {
        if !comments.contains(where: { $0.path == path && $0.line == line }) { comments.append(ReviewComment(path: path, line: line)) }
    }

    /// The comments as they are typed to the agent: each by its file and line, in the files' and the lines' order.
    var commentsText: String {
        let said = comments.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.sorted { ($0.path, $0.line) < ($1.path, $1.line) }
        guard !said.isEmpty else { return "" }
        return "Review comments on the changes:\n" + said.map { "- \(EditorPane.relative($0.path, to: root)):\($0.line + 1): \($0.text)" }.joined(separator: "\n") + "\n"
    }

    /// Sends them, and keeps them if there was no agent to send them to.
    func sendComments() {
        let text = commentsText
        if !text.isEmpty, send?(text) == true { comments = [] } else if !text.isEmpty { problem = "No agent’s pane in this project to send the comments to." }
    }
}

/// The files the quick open has found (⌘P): the folder's files by their names.
struct EditorSearch {
    var text = ""
    var files: [String] = []
    /// The one Return opens.
    var picked = 0
}

/// The Find view (⇧⌘F, the bar's magnifier): every line of the folder's files that has the text, under its file's
/// name with the lines round it, as Zed's project search shows them.
struct EditorFind {
    /// A line of a file: one that has the text, or one round it.
    struct Row: Sendable, Equatable {
        /// Its number in the file, from 1.
        let line: Int
        let text: String
        let hit: Bool
        /// The first of lines that do not follow those before them: a rule stands over it.
        var begins = false
    }

    struct File: Sendable, Identifiable {
        /// Its path in the folder.
        let path: String
        var rows: [Row] = []
        var marks: [[FileDiff.Mark]] = []
        var id: String { path }
    }

    var text = ""
    /// Aa, a whole word only, and the text read as a pattern (git's extended regular expression).
    var matchesCase = false, wholeWord = false, pattern = false
    var files: [File] = []
    /// The lines that have the text, in the files' order, and the one the arrows are at.
    var hits: [(path: String, line: Int)] = []
    var picked = 0
    var looking = false
    /// Raised each time the view is asked for: its field takes the keys.
    var asked = 0
    /// The folder is in no repository git can be asked about: text is looked for with `git grep`.
    var unasked = false

    /// Zed's: two lines round each line found.
    static let context = 2
    /// A text shorter than this is not looked for: every line has an `e`.
    static let least = 2
    /// The lines of git's answer that are read.
    static let most = 3000

    /// What marks the text in a line found: the text, or the pattern, as it was asked for.
    var expression: NSRegularExpression? {
        var asked = pattern ? text : NSRegularExpression.escapedPattern(for: text)
        if wholeWord { asked = "\\b(?:" + asked + ")\\b" }
        return try? NSRegularExpression(pattern: asked, options: matchesCase ? [] : .caseInsensitive)
    }

    /// `git grep -n --heading --break -C2`: a file's name on a line of its own, then `12:text` for a line found and
    /// `11-text` for one round it, `--` between lines that do not follow each other, an empty line between files.
    static func parse(_ output: String, limit: Int = most) -> [File] {
        var files: [File] = [], heading = true, begins = false
        for line in output.split(separator: "\n", maxSplits: limit, omittingEmptySubsequences: false).prefix(limit) {
            if line.isEmpty {
                heading = true
            } else if heading {
                files.append(File(path: String(line)))
                (heading, begins) = (false, false)
            } else if line == "--" {
                begins = true
            } else {
                let digits = line.prefix { $0.isASCII && $0.isNumber }
                guard let number = Int(digits), let mark = line.dropFirst(digits.count).first, mark == ":" || mark == "-", !files.isEmpty else { continue }
                files[files.count - 1].rows.append(Row(line: number, text: String(line.dropFirst(digits.count + 1).prefix(400)), hit: mark == ":", begins: begins))
                begins = false
            }
        }
        // A name git put in quotes (a control character in it) is no path to open.
        return files.filter { !$0.rows.isEmpty && !$0.path.hasPrefix("\"") }
    }
}

extension EditorPage {
    /// The file shown is in sight: not the Changes view, nor the Find view, in its place.
    var showsFile: Bool { !showsChanges && !showsFind }

    /// ⌘P: the quick open's field in the bar, with the keys; again, it is put away.
    func beginSearch() {
        guard search == nil else { return endSearch() }
        (search, naming) = (EditorSearch(), nil)
        Task {
            // The files as git lists them, what it leaves out left out; with no repository, those the tree has listed.
            if let top, !top.isEmpty, let all = await git.run(["-c", "core.quotePath=false", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], root) {
                names = all.split(separator: "\0").map(String.init)
            } else {
                names = listed.values.joined().filter { !$0.isDir }.map { EditorPane.relative($0.path, to: root) }.sorted()
            }
            if let text = search?.text, !text.isEmpty { search?.files = Self.matching(text, in: names) } // typed before the names were read
        }
    }

    func endSearch() {
        search = nil
        focus()
    }

    func look(for text: String) {
        guard search != nil, search?.text != text else { return } // a field writes its text back as it takes the keys
        search?.text = text
        search?.picked = 0
        search?.files = Self.matching(text, in: names)
    }

    /// The files whose names have `text`: one that begins with it first, then one that has it, then a path that has
    /// it, then a path that has its letters in their order; the shorter before the longer.
    nonisolated static func matching(_ text: String, in names: [String], limit: Int = 12) -> [String] {
        let wanted = text.lowercased().filter { !$0.isWhitespace }
        guard !wanted.isEmpty else { return [] }
        var found: [(rank: Int, name: String)] = []
        for name in names {
            let lower = name.lowercased(), file = (lower as NSString).lastPathComponent
            var rank = file.hasPrefix(wanted) ? 0 : file.contains(wanted) ? 1 : lower.contains(wanted) ? 2 : 3
            if rank == 3 {
                var rest = wanted[...]
                for letter in lower where letter == rest.first { rest = rest.dropFirst() }
                if !rest.isEmpty { rank = 4 }
            }
            if rank < 4 { found.append((rank, name)) }
        }
        return found.sorted { ($0.rank, $0.name.count, $0.name) < ($1.rank, $1.name.count, $1.name) }.prefix(limit).map(\.name)
    }

    /// Opens the file picked, or the one at `index`.
    func choose(_ index: Int? = nil) {
        guard let search else { return }
        let index = index ?? search.picked
        self.search = nil
        if search.files.indices.contains(index) { open(root + "/" + search.files[index], keep: true) } else { focus() }
    }

    // MARK: Find

    /// ⇧⌘F and the bar's magnifier: the Find view in the file's place, what was found last still in it. One line
    /// selected in the file is what is looked for.
    func beginFind() {
        if let view = current.flatMap({ open[$0] })?.view, let range = view.selectionManager.textSelections.first?.range, range.length > 0,
           NSMaxRange(range) <= view.textStorage.length {
            let selected = (view.textStorage.string as NSString).substring(with: range)
            if !selected.contains(where: \.isNewline), selected != finding.text { find(selected) }
        }
        (showsFind, search, naming) = (true, nil, nil)
        finding.asked += 1
    }

    func endFind() {
        showsFind = false
        focus()
    }

    /// Looks for `text`, or for the same text again with the ways it is read changed.
    func find(_ text: String? = nil) {
        if let text {
            guard text != finding.text else { return } // a field writes its text back as it takes the keys
            finding.text = text
        }
        let asked = finding.text, how = [finding.matchesCase, finding.wholeWord, finding.pattern]
        let same = { [weak self] in self.map { $0.finding.text == asked && [$0.finding.matchesCase, $0.finding.wholeWord, $0.finding.pattern] == how } == true }
        guard asked.count >= EditorFind.least else { return (finding.files, finding.hits, finding.picked, finding.looking) = ([], [], 0, false) }
        finding.looking = true
        Task {
            try? await Task.sleep(for: .milliseconds(200)) // not for each letter of a word typed
            guard same() else { return }
            if top == nil { await refreshGit() }
            // `git grep`: in the files git has or would take, never a binary one, the text as it is typed unless it
            // is a pattern. Over the editor's connection on a host, each word quoted, as its other git is.
            // shortcut: all of git's answer is read before its first lines are kept, and a host's answer over 256 KB
            // is none at all; `--max-count` would stop git early, once a host's git older than 2.38 is no concern.
            var found: String?
            if let top, !top.isEmpty {
                found = await git.run(["-c", "core.quotePath=false", "grep", "-n", "-I", "--untracked", "--no-color", "--no-column", "--no-full-name",
                                       "--no-textconv", "--heading", "--break", "-C\(EditorFind.context)"]
                                      + (how[0] ? [] : ["-i"]) + (how[1] ? ["-w"] : []) + [how[2] ? "-E" : "-F", "-e", asked, "--"], root)
            }
            guard same() else { return }
            let files = await Task.detached {
                EditorFind.parse(found ?? "").map { file in
                    var file = file
                    file.marks = FileDiff.marks(file.rows.map(\.text), CodeLanguage.detect(fileName: fileName(file.path)))
                    return file
                }
            }.value
            guard same() else { return }
            finding.files = files
            finding.hits = files.flatMap { file in file.rows.filter(\.hit).map { (file.path, $0.line) } }
            (finding.picked, finding.looking, finding.unasked) = (0, false, top?.isEmpty != false)
        }
    }

    /// The line found after the one the arrows are at, or before it, round the ends.
    func stepFind(_ offset: Int) {
        guard !finding.hits.isEmpty else { return }
        finding.picked = (finding.picked + offset + finding.hits.count) % finding.hits.count
    }

    /// Opens the file of a line found with the cursor on that line: the one given, or the one the arrows are at.
    func openFound(_ path: String? = nil, line: Int? = nil) {
        let at = finding.hits.indices.contains(finding.picked) ? finding.hits[finding.picked] : nil
        guard let path = path ?? at?.path, let line = line ?? at?.line else { return }
        open(root + "/" + path, at: line)
    }

    /// Opens a file with the cursor on a line of it, in sight.
    func open(_ path: String, at line: Int) {
        Task {
            if open[path] == nil { await read(path, keep: true, beside: false) }
            guard let file = open[path] else { return }
            file.landing = line
            keep(path)
            show(path)
            land(file)
        }
    }

    /// Its cursor goes to the line asked for, once its text view is in the window.
    fileprivate func land(_ file: OpenFile) {
        guard let line = file.landing, let controller = file.controller, controller.textView.window != nil else { return }
        file.landing = nil
        controller.setCursorPositions([CursorPosition(line: line, column: 1)], scrollToVisible: true)
    }
}

/// Keeps the file's unsaved mark, and hands the page its text view for the keys.
@MainActor
private final class EditorWatcher: @preconcurrency TextViewCoordinator {
    weak var file: OpenFile?
    weak var page: EditorPage?
    init(_ file: OpenFile, _ page: EditorPage) { (self.file, self.page) = (file, page) }
    func prepareCoordinator(controller: TextViewController) {
        file?.view = controller.textView
        file?.controller = controller
        // Shown by the user a moment ago: the keys are its own once it is in the window.
        if let page, page.claims, page.current == file?.path { DispatchQueue.main.async { page.focus() } }
    }
    func controllerDidAppear(controller _: TextViewController) {
        guard let file, let page else { return }
        DispatchQueue.main.async { page.land(file) }
    }
    /// A click in a file that is in sight beside another gives it the keys.
    func textViewDidChangeSelection(controller: TextViewController, newPositions _: [CursorPosition]) {
        guard let file, let page, page.current != file.path, controller.textView.window?.firstResponder === controller.textView else { return }
        page.attend(file.path)
    }
    func textViewDidChangeText(controller _: TextViewController) {
        guard let file, !file.loading else { return }
        if !file.dirty { file.dirty = true }
        page?.keep(file.path)
    }
}

/// A code editor pane: the folder's files as a tree beside the file open, its git changes marked, and the file's
/// diff against its last commit a click away. The same glass card as a terminal's pane; the code is on the glass.
struct EditorPane: View {
    let session: TerminalSession
    let page: EditorPage
    /// The pane's own buttons (split, maximize, close).
    let buttons: AnyView
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let offline = !session.isAttached || session.ended
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                if page.showsTree {
                    EditorTree(page: page).frame(width: 220)
                    Rectangle().fill(.separator).frame(width: 1).padding(.vertical, 4)
                }
                VStack(spacing: 0) {
                    if !page.tabs.isEmpty { EditorTabs(page: page) }
                    content.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 8)
            .opacity(offline ? 0 : 1)
            EditorBar(page: page).opacity(offline ? 0 : 1)
        }
        .overlay(alignment: .bottomLeading) {
            if !offline, page.search != nil { EditorSearchResults(page: page).padding(.leading, 8).padding(.bottom, EditorBar.height + 4) }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.paneRadius, style: .continuous))
        // A host's editor reads its files once its connection is up.
        .onChange(of: session.isAttached, initial: true) { if session.isAttached { page.start() } }
    }

    private var header: some View {
        let name = session.name ?? fileName(page.root)
        let file = page.current.map { page.open[$0] } ?? nil
        return HStack(spacing: 6) {
            Label(name, systemImage: TerminalSession.editorSymbol).font(Theme.chromeStrong).lineLimit(1)
                .contentShape(.rect)
                .draggable(Dragged(kind: .pane, id: session.id)) { DragChip(title: name, systemImage: TerminalSession.editorSymbol) }
            if let file {
                Text(Self.relative(file.path, to: page.root) + (file.dirty ? " ●" : ""))
                    .font(Theme.chromeRegular).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 2)
            buttons
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(height: Theme.paneHeader)
    }

    @ViewBuilder private var content: some View {
        if page.showsFind {
            EditorFindView(page: page)
        } else if page.showsChanges {
            EditorChanges(page: page)
        } else if !page.columns.isEmpty {
            // The files in sight share the width, a rule between them.
            HStack(spacing: 0) {
                ForEach(page.columns, id: \.self) { path in
                    if path != page.columns.first { Rectangle().fill(.separator).frame(width: 1).padding(.vertical, 4) }
                    if let file = page.open[path] { column(path, file).frame(maxWidth: .infinity, maxHeight: .infinity) }
                }
            }
        } else {
            Text(page.problem ?? (page.listed.isEmpty ? "Reading the folder…" : "Choose a file to open it."))
                .font(Theme.chromeRegular).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
        }
    }

    @ViewBuilder private func column(_ path: String, _ file: OpenFile) -> some View {
        if file.previewed {
            MarkdownPreview(text: file.text.string, font: EditorPalette.font(page.font),
                            folder: session.args == nil ? URL(filePath: path).deletingLastPathComponent() : nil) { link in
                // A link to a file beside this one opens it here; any other is the system's to open.
                guard link.scheme == nil, !link.path.isEmpty else { return false }
                page.open(URL(filePath: link.path, relativeTo: URL(filePath: path).deletingLastPathComponent()).standardizedFileURL.path, keep: true)
                return true
            }
            .simultaneousGesture(TapGesture().onEnded { page.attend(path) }) // it has no text view to say it was clicked in
            .id(path)
        } else {
            SourceEditor(file.text, language: file.language,
                         configuration: SourceEditorConfiguration(
                            appearance: .init(theme: EditorPalette.theme(dark: scheme == .dark), useThemeBackground: true,
                                              font: EditorPalette.font(page.font), lineHeightMultiple: page.font.lineHeight,
                                              wrapLines: page.wraps ?? file.wrapsItself),
                            peripherals: .init(showMinimap: false)),
                         state: Binding(get: { file.state }, set: { file.state = $0 }), undoManager: file.undo,
                         coordinators: [EditorWatcher(file, page)])
                .id(path)
        }
    }

    static func relative(_ path: String, to root: String) -> String {
        path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : fileName(path)
    }
}

/// The folder's files, as Zed's project panel has them: a file's icon by its kind, its name in the colour of what git
/// says of it (a folder's in that of the most telling change under it), what git leaves out faded, and a guide down
/// each open folder's files.
private struct EditorTree: View {
    let page: EditorPage

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(page.rows, id: \.entry.path) { row in
                    EditorTreeRow(page: page, entry: row.entry, depth: row.depth)
                }
            }
            .padding(.vertical, 4)
        }
        .scrollIndicators(.never)
    }
}

private struct EditorTreeRow: View {
    let page: EditorPage
    let entry: FileEntry
    let depth: Int
    @ViewState private var hovering = false

    static let indent: CGFloat = 14, icon: CGFloat = 16, height: CGFloat = 22

    var body: some View {
        let change = page.change(of: entry)
        let ignored = change == nil && page.isIgnored(entry)
        let shown = page.current == entry.path && page.showsFile
        let open = entry.isDir && page.expanded.contains(entry.path)
        HStack(spacing: 6) {
            Image(systemName: FileIcon.symbol(for: entry.name, folder: entry.isDir, open: open))
                .font(.system(size: 11)).foregroundStyle(.secondary).frame(width: Self.icon)
            Text(entry.name).lineLimit(1).truncationMode(.middle)
                // Zed's: a file unchanged is muted, so one changed stands out; the file shown is in full.
                .foregroundStyle(change.map { AnyShapeStyle($0.color) } ?? AnyShapeStyle(ignored ? GitChange.ignored : shown ? .primary : .secondary))
            if page.open[entry.path]?.dirty == true { Text("●").font(Theme.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 4)
            if let change {
                Text(entry.isDir ? "•" : change.letter).font(Theme.chromeStrong).foregroundStyle(change.color)
                    .opacity(entry.isDir ? 0.5 : 1)
            }
        }
        .font(Theme.body)
        .padding(.leading, 6 + CGFloat(depth) * Self.indent)
        .padding(.trailing, 8)
        .frame(height: Self.height)
        .background(alignment: .leading) {
            // A guide for each folder this row is in, down the middle of that folder's icon.
            ForEach(0..<depth, id: \.self) { level in
                Rectangle().fill(.separator).frame(width: 1)
                    .offset(x: 6 + CGFloat(level) * Self.indent + Self.icon / 2)
            }
        }
        .background {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            if shown {
                shape.fill(.tint.opacity(0.12)).overlay(shape.strokeBorder(.tint.opacity(0.7), lineWidth: 1))
            } else if hovering {
                shape.fill(.fill.quaternary)
            }
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        // One tap gesture, a second click told by the event's count: a file opened by one is only looked at. With ⌥
        // it opens beside the file shown, as VS Code's does.
        .onTapGesture {
            if entry.isDir { return page.toggle(entry) }
            page.open(entry, keep: (NSApp.currentEvent?.clickCount ?? 1) > 1, beside: NSEvent.modifierFlags.contains(.option))
        }
        .help(entry.path)
    }
}

/// The editor's own buttons, along its bottom as Zed's status bar has them: the files and git's changes at the left,
/// what the file shown is and how it shows at the right.
private struct EditorBar: View {
    let page: EditorPage

    var body: some View {
        let file = page.showsFile ? page.current.flatMap { page.open[$0] } : nil
        HStack(spacing: 2) {
            Button(page.showsTree ? "Hide Files" : "Show Files", systemImage: "sidebar.left") { page.showsTree.toggle() }
                .labelStyle(.iconOnly).buttonStyle(PaneButton())
            // The bar is where the editor is asked things: what to look for, and a new text's name.
            if page.naming != nil {
                EditorNameField(page: page)
            } else if page.search != nil {
                EditorSearchField(page: page)
            } else {
                BarButton(on: page.showsFind, help: page.showsFind ? "Back to the File" : "Find in Files (⇧⌘F)") {
                    if page.showsFind { page.endFind() } else { page.beginFind() }
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                Button("Open a File by Name", systemImage: "doc.text.magnifyingglass") { page.beginSearch() }
                    .labelStyle(.iconOnly).buttonStyle(PaneButton()).help("Open a File by Name (⌘P)")
                if let changes = page.changes {
                    BarButton(on: false, help: "Switch Branch") { page.askBranch() } label: {
                        Image(systemName: "arrow.triangle.branch")
                        if let branch = page.branch { Text(branch).lineLimit(1).truncationMode(.middle) }
                    }
                    // While the changes show the way back stays, though the last of them is gone.
                    if !changes.isEmpty || page.showsChanges {
                        BarButton(on: page.showsChanges && !page.showsFind, help: page.showsChanges ? "Back to the File" : "Show Changes") {
                            page.showChanges(!page.showsChanges)
                        } label: {
                            Image(systemName: "plusminus")
                            LineCount(added: page.lines.added, removed: page.lines.removed, files: changes.count)
                        }
                    }
                }
            }
            if let problem = page.problem, page.current != nil {
                Text(problem).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).padding(.leading, 6)
            }
            Spacer(minLength: 4)
            if let file {
                Text(file.language.id == .plainText ? "Plain Text" : file.language.name)
                    .foregroundStyle(.secondary).padding(.horizontal, 6)
                if file.isMarkdown {
                    BarButton(on: file.previewed, help: file.previewed ? "Edit (⇧⌘V)" : "Preview (⇧⌘V)") { file.previewed.toggle() } label: {
                        Image(systemName: "eye")
                    }
                }
                BarButton(on: page.wrapsNow, help: page.wrapsNow ? "Don’t Wrap Lines (⌥Z)" : "Wrap Lines (⌥Z)") { page.wraps = !page.wrapsNow } label: {
                    Image(systemName: "arrow.turn.down.left")
                }
            }
        }
        .font(Theme.chrome)
        .padding(.horizontal, 6)
        .frame(height: Self.height)
        .overlay(alignment: .top) { Rectangle().fill(.separator).frame(height: 1).padding(.horizontal, 8) }
    }

    static let height: CGFloat = 28
}

/// A button of the editor's bar: a symbol and maybe words, lit while what it turns on is on.
private struct BarButton<Label: View>: View {
    let on: Bool
    let help: String
    let action: () -> Void
    @ViewBuilder let label: Label
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) { label }
                .padding(.horizontal, 6)
                .frame(height: Theme.paneButton)
                .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .opacity(on || hovering ? 1 : 0.7)
                .background {
                    if on || hovering { Capsule().fill(on ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.fill.tertiary)) }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The open files as tabs over the editor.
private struct EditorTabs: View {
    let page: EditorPage
    /// Where each tab is in the strip, for a drag along it.
    @ViewState private var frames: [String: CGRect] = [:]

    var body: some View {
        // Two files of one name are told apart by their folders.
        let names = Dictionary(grouping: page.tabs, by: fileName).filter { $0.value.count > 1 }.keys
        ScrollView(.horizontal) {
            HStack(spacing: 2) {
                ForEach(page.tabs, id: \.self) { path in
                    // Dragged along the strip, a tab takes the place of the one whose middle the pointer has passed.
                    let drag = DragGesture(minimumDistance: 8, coordinateSpace: .named("editor-tabs")).onChanged { drag in
                        guard let mine = frames[path] else { return }
                        let over = frames.first { other in
                            other.key != path && other.value.minX <= drag.location.x && drag.location.x <= other.value.maxX
                                && (other.value.midX > mine.midX ? drag.location.x > other.value.midX : drag.location.x < other.value.midX)
                        }
                        if let over { page.move(path, to: over.key) }
                    }
                    let folder = fileName((path as NSString).deletingLastPathComponent)
                    EditorTab(title: fileName(path), detail: names.contains(fileName(path)) ? folder : nil,
                              passing: page.passing == path, dirty: page.open[path]?.dirty == true,
                              shown: page.showsFile && page.current == path,
                              inSight: page.showsFile && page.columns.contains(path),
                              show: {
                                  page.show(path)
                                  if (NSApp.currentEvent?.clickCount ?? 1) > 1 { page.keep(path) }
                              }, close: { page.close(path) })
                        .help(path)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("editor-tabs")) } action: { frames[path] = $0 }
                        .gesture(drag)
                        .contextMenu {
                            Button("Open to the Side") { page.show(path, beside: true) }.disabled(page.columns.contains(path))
                            Button("Show Alone") { page.alone(path) }.disabled(page.columns == [path])
                            Button("Close") { page.close(path) }
                        }
                }
                // A new text, plain and with no file yet; with ⌥, a file of the folder (the search).
                Button("New File", systemImage: "plus") { if NSEvent.modifierFlags.contains(.option) { page.beginSearch() } else { page.newFile() } }
                    .labelStyle(.iconOnly).buttonStyle(PaneButton()).help("New File (⌥: Open a File)")
            }
            .padding(.horizontal, 4)
            .coordinateSpace(.named("editor-tabs"))
            .animation(Theme.motion, value: page.tabs)
        }
        .scrollIndicators(.never)
        .frame(height: 26)
    }
}

/// A tab of the editor: its name, in italics while the file is only looked at, and a dot for edits not saved where
/// the pointer finds the button that closes it.
private struct EditorTab: View {
    let title: String
    var detail: String?
    var symbol: String?
    var passing = false
    var dirty = false
    let shown: Bool
    /// In sight beside the file shown, without the keys.
    var inSight = false
    let show: () -> Void
    let close: (() -> Void)?
    @ViewState private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(Theme.caption) }
            Text(title).italic(passing).lineLimit(1)
            if let detail { Text(detail).foregroundStyle(.secondary).lineLimit(1) }
            if let close {
                Button("Close", systemImage: hovering || !dirty ? "xmark" : "circle.fill", action: close)
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.secondary).frame(width: 12, height: 12).contentShape(.rect)
                    .opacity(hovering || dirty || shown ? 1 : 0)
            }
        }
        .font(Theme.chromeRegular)
        .foregroundStyle(shown ? .primary : .secondary)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background {
            if shown || inSight || hovering { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(shown ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary)) }
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture(perform: show)
        .accessibilityAddTraits(shown ? [.isButton, .isSelected] : .isButton)
    }
}

/// The code's colours, light and dark, on the glass: no background of its own.
enum EditorPalette {
    static func theme(dark: Bool) -> EditorTheme {
        func color(_ night: UInt32, _ day: UInt32) -> EditorTheme.Attribute { .init(color: rgb(dark ? night : day)) }
        let text = EditorTheme.Attribute(color: .labelColor)
        return EditorTheme(
            text: text, insertionPoint: .controlAccentColor, invisibles: .init(color: .tertiaryLabelColor),
            // Clear, but in RGB: the editor reads its brightness to tell light from dark (`MinimapView.setTheme`), and
            // a catalog colour such as `.clear` raises there.
            background: NSColor(srgbRed: dark ? 0 : 1, green: dark ? 0 : 1, blue: dark ? 0 : 1, alpha: 0), lineHighlight: NSColor.labelColor.withAlphaComponent(0.06),
            selection: NSColor.selectedTextBackgroundColor.withAlphaComponent(0.6),
            keywords: color(0xFF7AB2, 0xAD3DA4), commands: color(0x67B7A4, 0x326D74), types: color(0x5DD8FF, 0x0B4F79),
            attributes: color(0xCC9768, 0x947100), variables: color(0x41A1C0, 0x0F68A0), values: color(0xA167E6, 0x6C36A9),
            numbers: color(0xD9C97C, 0x1C00CF), strings: color(0xFF8170, 0xC41A16), characters: color(0xD9C97C, 0x1C00CF),
            comments: color(0x7F8C98, 0x5D6C79)
        )
    }

    private static func rgb(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    /// The terminal's own font at its own size, as Settings names it, else the one it has built in: code reads in
    /// the editor as it does in the pane beside it.
    @MainActor static func font(_ font: TerminalFont) -> NSFont { SoltzTerminalModel.plainFont(family: font.family, size: font.size) }
}
