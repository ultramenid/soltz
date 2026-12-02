// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import SoltzFilesUI
import SoltzTerminal
@testable import Soltz
import Testing

/// Projects (Projects.swift): what git says of a pane's folder, the ports its programs listen on, and the review
/// comments typed to an agent.
struct ProjectTests {
    @Test func ports() {
        #expect(Workspace.parsePorts("p4120\nf23\nn*:3000\nn127.0.0.1:5173\np4121\nn[::1]:3000\n") == [3000, 5173])
        #expect(Workspace.parsePorts("").isEmpty)
    }

    /// Lines changed as Zed counts them: each file's put in and taken out, a binary file's `-` as none.
    @Test func lines() {
        let lines = Workspace.parseLines("12\t3\tApp/a.swift\n-\t-\tIcon.png\n0\t7\tdocs/old\ttab.md\n")
        #expect(lines.added == 12 && lines.removed == 10)
        #expect(Workspace.parseLines("") == (added: 0, removed: 0))
    }

    /// A folder's repository, its branch and its changed files; none for a folder in no repository, and none for one
    /// whose own config names a filter, which git would run.
    @Test func repository() async throws {
        let git = GitRunner.local
        guard await git.run(["--version"], NSTemporaryDirectory()) != nil else { return } // no git on this Mac
        let folder = FileManager.default.temporaryDirectory.appending(path: "soltz-project-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appending(path: "Sources"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.path(percentEncoded: false)
        #expect(await Workspace.repository(git, at: path) == nil)
        try Data("one\n".utf8).write(to: folder.appending(path: "a.txt"))
        _ = await git.run(["init", "-q", "-b", "work"], path)
        _ = await git.run(["add", "."], path)
        _ = await git.run(["-c", "user.name=Soltz", "-c", "user.email=test@soltz.invalid", "commit", "-qm", "First"], path)
        try Data("two\n".utf8).write(to: folder.appending(path: "a.txt"))
        try Data("new\n".utf8).write(to: folder.appending(path: "Sources/b.txt"))
        // Asked from a folder inside it: the repository's top.
        let found = try #require(await Workspace.repository(git, at: path + "/Sources"))
        #expect(found.top.hasSuffix("/" + folder.lastPathComponent))
        #expect(found.branch == "work" && found.changed == 2)
        _ = await git.run(["config", "filter.run.clean", "touch /tmp/soltz-should-not-run"], path)
        #expect(await Workspace.repository(git, at: path) == nil)
    }

    /// Comments are typed to the agent by file and line, in order, the empty ones left out; sent, they are gone, and
    /// kept where there is no agent to take them.
    @MainActor @Test func comments() {
        let files = LocalFileProvider()
        let page = EditorPage(root: "/repo", font: TerminalFont(), files: { files }, git: GitRunner { _, _ in nil })
        page.comment(on: "/repo/Sources/b.swift", line: 9)
        page.comment(on: "/repo/a.swift", line: 2)
        page.comment(on: "/repo/a.swift", line: 2) // one a line
        page.comment(on: "/repo/a.swift", line: 0)
        #expect(page.comments.count == 3 && page.commentsText.isEmpty)
        page.comments[0].text = "Keep the cache"
        page.comments[1].text = "Rename this"
        let text = "Review comments on the changes:\n- Sources/b.swift:10: Keep the cache\n- a.swift:3: Rename this\n"
        #expect(page.commentsText == text)
        var sent: [String] = []
        page.send = { _ in false }
        page.sendComments()
        #expect(page.comments.count == 3 && page.problem != nil)
        page.send = { sent.append($0); return true }
        page.sendComments()
        #expect(sent == [text] && page.comments.isEmpty)
    }
}
