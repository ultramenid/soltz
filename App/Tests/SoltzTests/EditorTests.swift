// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import SoltzTerminal
import SoltzFilesUI
@testable import Soltz
import Testing

/// The code editor's git: what `status` and `diff` say, read, and a host's command quoted (EditorPane.swift).
struct EditorTests {
    @Test func status() {
        let status = " M Sources/a.swift\0A  new.txt\0?? notes/todo.md\0 D gone.c\0R  renamed.swift\0old name.swift\0MM both.swift\0"
        let changes = EditorPage.parseStatus(status, top: "/repo")
        #expect(changes["/repo/Sources/a.swift"] == .modified)
        #expect(changes["/repo/new.txt"] == .added)
        #expect(changes["/repo/notes/todo.md"] == .added)
        #expect(changes["/repo/gone.c"] == .deleted)
        #expect(changes["/repo/renamed.swift"] == .modified)
        #expect(changes["/repo/old name.swift"] == nil) // a rename's old path is not a file here
        #expect(changes["/repo/both.swift"] == .modified)
        #expect(changes.count == 6)
    }

    /// `--branch` puts the branch first; both sides changed is a conflict; a folder shows the most telling change.
    @Test func branchAndConflict() {
        let status = "## main...origin/main [ahead 1]\0UU both.swift\0AA twice.txt\0 M a.swift\0"
        #expect(EditorPage.parseBranch(status) == "main")
        #expect(EditorPage.parseBranch("## No commits yet on dev\0") == "dev")
        #expect(EditorPage.parseBranch("## HEAD (no branch)\0") == nil)
        #expect(EditorPage.parseBranch(" M a.swift\0") == nil)
        let changes = EditorPage.parseStatus(status, top: "/repo")
        #expect(changes == ["/repo/both.swift": .conflict, "/repo/twice.txt": .conflict, "/repo/a.swift": .modified])
        #expect([GitChange.added, .modified, .deleted].min { $0.rank < $1.rank } == .deleted)
    }

    /// The bar's branch: the repository's own branches are listed, and one chosen is checked out. An open file takes
    /// the branch's text; where git would write over what is not committed it switches nothing, and that is said.
    @MainActor @Test func switchingBranch() async throws {
        #expect(EditorPage.parseBranches("main\ndev\n(HEAD detached at 1a2b3c4)\n-x\n") == ["main", "dev"])
        let folder = FileManager.default.temporaryDirectory.appending(path: "soltz-branch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.path(percentEncoded: false), file = folder.appending(path: "a.txt")
        func git(_ args: String...) async { _ = await GitRunner.local.run(["-c", "user.name=Soltz", "-c", "user.email=test@soltz.invalid"] + args, root) }
        try Data("main\n".utf8).write(to: file)
        await git("init", "-q", "-b", "main")
        await git("add", ".")
        await git("commit", "-qm", "First")
        await git("checkout", "-qb", "dev")
        try Data("dev\n".utf8).write(to: file)
        await git("commit", "-qam", "Second")
        let files = LocalFileProvider()
        let page = EditorPage(root: root, font: TerminalFont(), files: { files }, git: .local)
        func wait(_ done: () -> Bool) async -> Bool {
            for _ in 0..<300 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
            return done()
        }
        page.start()
        guard await wait({ page.branch == "dev" }) else { return } // no git on this Mac
        let path = page.root + "/a.txt"
        page.open(path, keep: true)
        #expect(await wait { page.open[path]?.text.string == "dev\n" })
        await page.switchBranch(to: "main")
        #expect(page.branch == "main" && page.problem == nil && page.open[path]?.text.string == "main\n")
        try Data("mine\n".utf8).write(to: URL(filePath: path)) // not committed, and dev's differs: git will not write over it
        await page.switchBranch(to: "dev")
        #expect(page.branch == "main" && page.problem != nil)
        await page.switchBranch(to: "-x") // never a word git reads as an option
        #expect(page.branch == "main")
    }

    /// A file's icon by its whole name before its ending, a folder's by what it is called.
    @Test func fileIcons() {
        #expect(FileIcon.symbol(for: "package.json", folder: false, open: false) == "shippingbox")
        #expect(FileIcon.symbol(for: "settings.json", folder: false, open: false) == "curlybraces")
        #expect(FileIcon.symbol(for: ".env.example", folder: false, open: false) == "key")
        #expect(FileIcon.symbol(for: "welcome.blade.php", folder: false, open: false) == "chevron.left.forwardslash.chevron.right")
        #expect(FileIcon.symbol(for: "README.md", folder: false, open: false) == "info.circle")
        #expect(FileIcon.symbol(for: "config", folder: true, open: false) == "folder.badge.gearshape")
        #expect(FileIcon.symbol(for: "app", folder: true, open: true) == "folder.fill")
    }

    /// A diff with the whole file as context is its rows side by side: a line taken out beside the line put in its
    /// place, a line only added beside none, and the words that differ in a pair.
    @Test func diff() {
        let text = """
        diff --git a/a.swift b/a.swift
        index 1..2 100644
        --- a/a.swift
        +++ b/a.swift
        @@ -1,4 +1,5 @@
         let a = 1
        -let b = 2
        +let b = 3
        +let c = 4
         one
         two
         last
        \\ No newline at end of file

        """
        let diff = FileDiff.parse(text)
        #expect(diff.rows == [.init(old: 0, new: 0, changed: false), .init(old: 1, new: 1, changed: true), .init(old: nil, new: 2, changed: true),
                              .init(old: 2, new: 3, changed: false), .init(old: 3, new: 4, changed: false), .init(old: 4, new: 5, changed: false)])
        #expect(diff.old.lines == ["let a = 1", "let b = 2", "one", "two", "last"])
        #expect(diff.new.lines == ["let a = 1", "let b = 3", "let c = 4", "one", "two", "last"])
        #expect((diff.added, diff.removed) == (2, 1))
        #expect(diff.old.words[1] == [NSRange(location: 8, length: 1)])
        #expect(diff.new.words[1] == [NSRange(location: 8, length: 1)])
        // In sight: the changes and two lines round them; the last line waits for its arrow.
        let coloured = diff.coloured(as: .swift)
        #expect(coloured.shown == IndexSet(0..<5))
        #expect(coloured.new.marks[1].contains { $0.name.hasPrefix("keyword") && $0.range == NSRange(location: 0, length: 3) })
        #expect(FileDiff.parse("").rows.isEmpty)
        #expect(FileDiff(added: "a\nb\n").rows == [.init(old: nil, new: 0, changed: true), .init(old: nil, new: 1, changed: true)])
    }

    @Test func words() {
        #expect(FileDiff.tokens("a_b(c1, 2)").map(\.length) == [3, 1, 2, 1, 1, 1, 1])
        // Nothing in common: the lines are changed whole, no word marked.
        #expect(FileDiff.words("alpha", "beta + 1").old.isEmpty)
        let changed = FileDiff.words("session.showsFiles ? a : b", "session.symbol")
        #expect(changed.new == [NSRange(location: 8, length: 6)])
    }

    /// A Markdown text as the blocks its preview draws: an item's mark at its first block, a task's box, a table's rows.
    @Test func markdown() {
        let blocks = Markdown.blocks("# Title\n\ntext *here*\n\n- [x] done\n- two\n  1. inner\n\n> said\n\n```sh\nls\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n---\n")
        #expect(blocks.map(\.kind) == [.heading(1), .paragraph, .paragraph, .paragraph, .paragraph, .paragraph, .code("sh"), .table, .rule])
        #expect(blocks.map(\.marker) == [nil, nil, "☑", "•", "1.", nil, nil, nil, nil])
        #expect(blocks.map(\.depth) == [0, 0, 1, 1, 2, 0, 0, 0, 0])
        #expect(String(blocks[2].text.characters) == "done")
        #expect(blocks[5].quoted)
        #expect(blocks[7].cells.map { $0.map { String($0.characters) } } == [["A", "B"], ["1", "2"]])
    }

    /// The editor's tabs and its files side by side: a file only looked at gives its tab to the next, one kept does
    /// not; a file opened beside is in sight with the first; closing the one with the keys gives them to the other.
    @MainActor @Test func tabsAndColumns() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "soltz-editor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = ["a.txt", "b.txt", "c.txt"].map { folder.appending(path: $0).path(percentEncoded: false) }
        for path in paths { try Data("text\n".utf8).write(to: URL(filePath: path)) }
        let files = LocalFileProvider()
        let page = EditorPage(root: folder.path(percentEncoded: false), font: TerminalFont(), files: { files }, git: GitRunner { _, _ in nil })
        func opened(_ path: String) async -> Bool {
            for _ in 0..<200 where page.current != path { try? await Task.sleep(for: .milliseconds(10)) }
            return page.current == path
        }
        page.open(paths[0])
        #expect(await opened(paths[0]))
        page.open(paths[1]) // one click each: the second has the first's tab
        #expect(await opened(paths[1]))
        #expect(page.tabs == [paths[1]] && page.passing == paths[1] && page.open[paths[0]] == nil)
        page.keep(paths[1]) // as typing in it would
        page.open(paths[0], keep: true)
        #expect(await opened(paths[0]))
        #expect(page.tabs == [paths[1], paths[0]] && page.passing == nil && page.columns == [paths[0]])
        page.open(paths[2], beside: true)
        #expect(await opened(paths[2]))
        #expect(page.columns == [paths[0], paths[2]] && page.tabs == [paths[1], paths[0], paths[2]])
        page.show(paths[1]) // in the place of the file with the keys
        #expect(page.columns == [paths[0], paths[1]] && page.current == paths[1])
        page.show(paths[0]) // in sight already: the keys only
        #expect(page.columns == [paths[0], paths[1]] && page.current == paths[0])
        page.close(paths[0])
        #expect(page.columns == [paths[1]] && page.current == paths[1] && page.tabs == [paths[1], paths[2]])
        page.close(paths[1])
        #expect(page.columns == [paths[2]] && page.current == paths[2])
        page.close(paths[2])
        #expect(page.columns.isEmpty && page.current == nil && page.tabs.isEmpty)
    }

    /// In a pane too narrow for two columns the rows are the lines of one: of each change the old lines, then the new.
    @Test func oneColumn() {
        let rows: [FileDiff.Row] = [.init(old: 0, new: 0, changed: false), .init(old: 1, new: 1, changed: true), .init(old: 2, new: 2, changed: true),
                                    .init(old: nil, new: 3, changed: true), .init(old: 3, new: 4, changed: false), .init(old: 4, new: nil, changed: true)]
        let lines = FileDiff.unified(rows, 0..<6).map { "\($0.index)\($0.old ? "-" : "+")" }
        #expect(lines == ["0+", "1-", "2-", "1+", "2+", "3+", "4+", "5-"])
        #expect(FileDiff.unified(rows, 1..<3).map(\.index) == [1, 2, 1, 2])
    }

    /// A name from a host reaches its shell as one word, whatever is in it.
    @Test func quoting() {
        #expect(GitRunner.quoted("a b") == "'a b'")
        #expect(GitRunner.quoted("it's") == "'it'\\''s'")
        #expect(GitRunner.quoted("$(rm -rf ~); `x`") == "'$(rm -rf ~); `x`'")
    }

    /// ⌘D: a cursor takes its word, then each press the next place that text is, round the end, and no place twice.
    @Test func selectingNext() {
        let text = "let name = name + rename\nname" as NSString
        func range(_ location: Int, _ length: Int) -> NSRange { NSRange(location: location, length: length) }
        #expect(EditorPage.selectingNext(in: text, [range(6, 0)]) == [range(4, 4)])   // in the word
        #expect(EditorPage.selectingNext(in: text, [range(8, 0)]) == [range(4, 4)])   // after its last letter
        #expect(EditorPage.selectingNext(in: text, [range(9, 0)]) == [range(9, 0)])   // at no word
        var selected = [range(11, 4)]
        selected = EditorPage.selectingNext(in: text, selected)
        #expect(selected == [range(11, 4), range(20, 4)]) // any place the text is, as VS Code's ⌘D from a selection
        selected = EditorPage.selectingNext(in: text, selected)
        selected = EditorPage.selectingNext(in: text, selected)
        #expect(selected == [range(11, 4), range(20, 4), range(25, 4), range(4, 4)])
        #expect(EditorPage.selectingNext(in: text, selected) == selected)
        #expect(EditorPage.selectingNext(in: "aaa", [range(0, 2)]) == [range(0, 2)]) // none that lies over one selected
        // Begun at a cursor, a run finds whole words only: not the `name` in `rename`.
        selected = [range(4, 4)]
        selected = EditorPage.selectingNext(in: text, selected, wholeWord: true)
        selected = EditorPage.selectingNext(in: text, selected, wholeWord: true)
        #expect(selected == [range(4, 4), range(11, 4), range(25, 4)])
        #expect(EditorPage.selectingNext(in: text, selected, wholeWord: true) == selected)
    }

    /// ⇧⌘L: every place the text is, a cursor's word first, whole words when begun at a cursor.
    @Test func selectingAll() {
        let text = "let name = name + rename\nname" as NSString
        func range(_ location: Int, _ length: Int) -> NSRange { NSRange(location: location, length: length) }
        #expect(EditorPage.selectingAll(in: text, [range(6, 0)], wholeWord: true) == [range(4, 4), range(11, 4), range(25, 4)])
        #expect(EditorPage.selectingAll(in: text, [range(11, 4)]) == [range(4, 4), range(11, 4), range(20, 4), range(25, 4)])
        #expect(EditorPage.selectingAll(in: text, [range(9, 0)]) == [range(9, 0)]) // at no word
    }

    /// The search: files by name, the nearest first, and `git grep`'s lines.
    @Test func searching() {
        let names = ["Sources/EditorPane.swift", "Sources/Pane/Editor.md", "README.md", "Tests/EditorTests.swift", "Sources/Theme.swift"]
        #expect(EditorPage.matching("editor", in: names) == ["Sources/Pane/Editor.md", "Tests/EditorTests.swift", "Sources/EditorPane.swift"])
        #expect(EditorPage.matching("pane", in: names) == ["Sources/EditorPane.swift", "Sources/Pane/Editor.md"])
        #expect(EditorPage.matching("thsw", in: names) == ["Sources/Theme.swift"])
        #expect(EditorPage.matching(" ", in: names).isEmpty && EditorPage.matching("zzz", in: names).isEmpty)
        // `git grep --heading --break -C`: a line found has `:` after its number, one round it `-`.
        let files = EditorFind.parse("a b.swift\n11-func a() {\n12:    let x = 1\n13-}\n--\n40:x-1:2\n\nsrc/c.md\n3:x: y\n\n\"odd\\n.md\"\n1:x\n")
        #expect(files.map(\.path) == ["a b.swift", "src/c.md"])
        #expect(files[0].rows == [.init(line: 11, text: "func a() {", hit: false), .init(line: 12, text: "    let x = 1", hit: true),
                                  .init(line: 13, text: "}", hit: false), .init(line: 40, text: "x-1:2", hit: true, begins: true)])
        #expect(files[1].rows == [.init(line: 3, text: "x: y", hit: true)])
        var find = EditorFind()
        (find.text, find.wholeWord) = ("a.b", true)
        let marked = { (line: String) in find.expression?.matches(in: line, range: NSRange(location: 0, length: line.utf16.count)).map(\.range.location) }
        #expect(marked("A.B axb xa.b a.b") == [0, 13]) // not a pattern, any case, a whole word
    }

    /// A new file's name stays in the folder.
    @Test func newNames() {
        #expect(EditorPage.isNewName("notes.txt") && EditorPage.isNewName("docs/a b.md") && EditorPage.isNewName(".env"))
        for name in ["", "/etc/passwd", "../x", "a/../../x", "a//b", "a/", ".", "a\nb"] { #expect(!EditorPage.isNewName(name)) }
    }
}
