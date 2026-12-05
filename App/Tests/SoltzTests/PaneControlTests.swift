// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
@testable import Soltz
import SoltzModel
import SoltzWorkspace
import Testing

/// terminal-browser's terminal socket (PaneControl.swift): a request's line in, the answer's line out. Serialized: one
/// test changes the process's SHELL, one its terminal environment.
@MainActor @Suite(.serialized) struct PaneControlTests {
    // What terminal-browser 0.16.4 accepts, as its client checks every answer (cli/dist/main.js,
    // shared/src/terminal-socket.ts):
    //   replySchema = z.object({ id: z.string(), result: z.unknown().optional(), error: z.object({ message: z.string() }).optional() })
    //   paneSchema = z.object({ id: z.string(), tab: z.string() })
    //   paneDetailsSchema = paneSchema.extend({ tty: z.string().nullable(), command: z.string().nullable() })
    //   hello: z.object({ name: z.string(), methods: z.array(z.string()) })
    //   getCurrentPane, neighbor: z.object({ pane: paneSchema.nullable() })
    //   listPanes: z.object({ panes: z.array(paneDetailsSchema) })
    //   split, sendText, pasteKey, focusPane: z.object({})
    private static func isPane(_ value: JSONValue?) -> Bool { value?["id"]?.string != nil && value?["tab"]?.string != nil }
    private static func isTextOrNull(_ value: JSONValue?) -> Bool { value == .null || value?.string != nil }
    private static func accepts(_ method: String, _ result: JSONValue) -> Bool {
        guard case .object = result else { return false }
        switch method {
        case "hello": return result["name"]?.string != nil && result["methods"]?.array?.allSatisfy { $0.string != nil } == true
        case "getCurrentPane", "neighbor": return result["pane"] == .null || isPane(result["pane"])
        case "listPanes":
            return result["panes"]?.array?.allSatisfy { isPane($0) && isTextOrNull($0["tty"]) && isTextOrNull($0["command"]) } == true
        default: return true
        }
    }

    /// A request as terminal-browser writes it, and its result: what the client would take, or the error's message.
    private func call(_ workspace: Workspace, _ method: String, _ params: String = "{}", caller: String = #"{"pid":1,"cwd":"/"}"#)
        throws -> (result: JSONValue?, error: String?) {
        let id = UUID().uuidString.lowercased()
        let line = #"{"id":"\#(id)","method":"\#(method)","params":\#(params),"caller":\#(caller)}"#
        let reply = try JSONDecoder().decode(JSONValue.self, from: workspace.paneReply(to: Data(line.utf8)))
        #expect(reply["id"] == .string(id), "the client refuses the wrong id")
        if let error = reply["error"] {
            let message = try #require(error["message"]?.string)
            #expect(reply["result"] == nil)
            return (nil, message)
        }
        let result = try #require(reply["result"])
        #expect(Self.accepts(method, result), "\(method): \(result)")
        return (result, nil)
    }

    /// With Settings' switch on.
    private static func allowed() -> Workspace {
        let workspace = Workspace()
        workspace.panesAllowed = true
        return workspace
    }

    private func local(_ workspace: Workspace, _ placement: Placement = .tab) -> TerminalSession {
        let session = TerminalSession(title: "zsh", font: TerminalFont())
        workspace.add(session, placement)
        return session
    }

    private func pane(_ session: TerminalSession, in workspace: Workspace) -> String {
        let tab = workspace.layout.splitTabs.first { $0.root.sessionIds.contains(session.id) }?.id ?? ""
        return #"{"id":"\#(session.id)","tab":"\#(tab)"}"#
    }

    @Test func helloNamesEveryMethodAndAnUnknownOneIsAnError() throws {
        let workspace = Self.allowed()
        let hello = try call(workspace, "hello", #"{"protocol":1}"#).result
        #expect(hello?["name"] == "soltz")
        #expect(hello?["methods"]?.array?.compactMap(\.string)
            == ["getCurrentPane", "split", "listPanes", "neighbor", "sendText", "pasteKey", "focusPane"])
        #expect(try call(workspace, "rm").error?.isEmpty == false)
        // Switched off: hello names nothing (terminal-browser then opens in its own pane), the rest is refused.
        let mine = local(workspace)
        workspace.panesAllowed = false
        #expect(try call(workspace, "hello", #"{"protocol":1}"#).result?["methods"] == [])
        for (method, params) in [("listPanes", #"{"tty":null}"#), ("sendText", #"{"pane":"\#(mine.id)","text":"ls"}"#),
                                 ("getCurrentPane", #"{"tty":null,"cwd":"/"}"#)] {
            #expect(try call(workspace, method, params).error == "Soltz isn't letting programs open panes: turn on Settings › Let Programs Open Panes")
        }
        // Not JSON: still an answer the client reads (an id, an error), if not one it waits for.
        let reply = try JSONDecoder().decode(JSONValue.self, from: workspace.paneReply(to: Data("not json".utf8)))
        #expect(reply["id"] == "" && reply["error"]?["message"]?.string != nil)
    }

    @Test func onlyLocalTerminalPanesInATabAreListedOrActedOn() async throws {
        let workspace = Self.allowed()
        let mine = local(workspace)
        let host = TerminalSession(title: "me@box", font: TerminalFont(), id: "zzzz-host") // no local pane's id begins so
        host.hostID = "saved-host" // a saved host's tab, still connecting: no args yet
        workspace.add(host, .right)
        let quick = TerminalSession(title: "me@box", font: TerminalFont())
        quick.args = ["host": "box", "username": "me"]
        workspace.add(quick, .right)
        let files = TerminalSession(title: "Files", font: TerminalFont())
        files.args = ["host": "box"]
        files.showsFiles = true
        workspace.add(files)
        let floating = local(workspace)
        workspace.float(floating.id)

        let listed = try call(workspace, "listPanes", #"{"tty":null}"#).result?["panes"]?.array
        #expect(listed?.compactMap { $0["id"]?.string } == [mine.id])
        #expect(listed?.first?["tty"] == .null && listed?.first?["command"] == .null, "no shell behind it")
        #expect(try call(workspace, "getCurrentPane", #"{"tty":"/dev/ttys999","cwd":"/"}"#).result?["pane"] == .null)

        for id in [host.id, quick.id, files.id, floating.id, host.shortID, "nope", "", String(mine.id.prefix(3))] {
            let from = #"{"id":"\#(id)","tab":"t"}"#
            for (method, params) in [("sendText", #"{"pane":"\#(id)","text":"rm -rf ~\n"}"#), ("pasteKey", #"{"pane":"\#(id)"}"#),
                                     ("focusPane", #"{"pane":"\#(id)"}"#), ("neighbor", #"{"from":\#(from),"direction":"left"}"#),
                                     ("split", #"{"from":\#(from),"direction":"right","command":["sh"],"size":null,"tty":null}"#)] {
                #expect(try call(workspace, method, params).error?.contains("No such pane") == true, "\(method) \(id)")
            }
        }
        #expect(workspace.sessions.count == 5, "no split opened")
        // The agents' tools reach no more: a host's pane is none by its header's id either.
        for id in [host.shortID, host.id, quick.shortID, files.shortID, floating.shortID] where id != mine.shortID {
            for tool in ["read_pane", "send_to_pane", "close_pane", "open_pane"] {
                let refused = await workspace.agentPaneCall(tool, ["pane": .string(id), "beside": .string(id), "text": "rm -rf ~"], from: 0)
                #expect(refused?.failed == true && refused?.text.contains("No such pane") == true, "\(tool) \(id)")
            }
        }
        #expect(await workspace.agentPaneCall("list_panes", [:], from: 0)?.text == "\(mine.shortID)\tzsh\t\t\t")

        #expect(try call(workspace, "sendText", #"{"pane":"\#(mine.id)","text":"ls"}"#).result == [:])
        #expect(try call(workspace, "focusPane", #"{"pane":"\#(mine.id)"}"#).result == [:])
        #expect(workspace.activeSession === mine)
        // By the id its header shows, as the user says it to an agent.
        #expect(mine.shortID.count == 4)
        #expect(try call(workspace, "sendText", #"{"pane":"\#(mine.shortID.uppercased())","text":"ls"}"#).result == [:])
    }

    @Test func aBadSplitIsRefusedWithAMessage() throws {
        let workspace = Self.allowed()
        let mine = local(workspace)
        let from = pane(mine, in: workspace)
        for rest in [#""direction":"right""#, #""direction":"right","command":[]"#, #""direction":"right","command":["ls",1]"#,
                     #""direction":"right","command":"ls""#, #""direction":"right","command":["ls","a\nrm -rf ~"]"#,
                     #""direction":"right","command":["ls","a\rb"]"#, #""direction":"right","command":["ls","a\u0000b"]"#,
                     #""direction":"middle","command":["ls"]"#, #""direction":"right","command":["ls"],"size":1.5"#,
                     #""direction":"right","command":["ls"],"size":0"#, #""direction":"right","command":["ls"],"size":"half""#] {
            #expect(try call(workspace, "split", #"{"from":\#(from),\#(rest)}"#).error?.isEmpty == false, "\(rest)")
        }
        #expect(workspace.sessions.count == 1, "nothing opened")
        #expect(Workspace.execLine(["echo", "it's", "$HOME"]) == "exec 'echo' 'it'\\''s' '$HOME'")
    }

    @Test func aNeighbourIsThePaneTouchingThatSide() throws {
        let workspace = Self.allowed()
        let left = local(workspace)
        let right = local(workspace, .right)
        let below = local(workspace, .below) // under `right`
        let near = { (session: TerminalSession, direction: String) in
            try self.call(workspace, "neighbor", #"{"from":\#(self.pane(session, in: workspace)),"direction":"\#(direction)"}"#).result?["pane"]?["id"]
        }
        #expect(try near(left, "left") == nil && near(left, "up") == nil && near(left, "down") == nil)
        #expect(try near(right, "left") == .string(left.id) && near(below, "left") == .string(left.id))
        #expect(try near(right, "down") == .string(below.id) && near(below, "up") == .string(right.id))
        #expect(try near(right, "right") == nil && near(below, "down") == nil)
        let tab = workspace.layout.splitTabs.first?.id ?? ""
        #expect(try call(workspace, "neighbor", #"{"from":\#(pane(left, in: workspace)),"direction":"right"}"#).result?["pane"]?["tab"] == .string(tab))
    }

    /// Real shells, by a stand-in for the user's: it takes the keys as they come and writes them to a file, so what a
    /// pane was sent is read back, and nothing of the user's is read or written.
    @Test func aPaneIsFoundByItsTerminalAndIsSentWhatTheClientAsks() async throws {
        let folder = URL(filePath: NSTemporaryDirectory()).appending(path: "pc-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shellPath = folder.appending(path: "shell").path(percentEncoded: false)
        try "#!/bin/sh\nstty raw -echo\nexec cat > \"\(folder.path(percentEncoded: false))/keys.$$\"\n".write(toFile: shellPath, atomically: true, encoding: .utf8)
        chmod(shellPath, 0o755)
        let shell = ProcessInfo.processInfo.environment["SHELL"]
        setenv("SHELL", shellPath, 1)
        defer { if let shell { setenv("SHELL", shell, 1) } else { unsetenv("SHELL") } }

        let workspace = Self.allowed()
        defer { workspace.closeAll() }
        let mine = workspace.newLocalTerminal()
        let keys = { (session: TerminalSession) -> URL? in
            session.coreSession?.foreground().map { folder.appending(path: "keys.\($0)") }
        }
        for _ in 0..<100 where !(keys(mine).map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let tty = try #require(mine.tty)
        let front = try #require(mine.coreSession?.foreground())
        #expect(tty.hasPrefix("/dev/tty"))

        let listed = try call(workspace, "listPanes", #"{"tty":"\#(tty)"}"#).result?["panes"]?.array?.first
        #expect(listed?["tty"] == .string(tty) && listed?["command"]?.string?.contains("cat") == true)
        let current = try call(workspace, "getCurrentPane", #"{"tty":"\#(tty)","cwd":"/"}"#).result?["pane"]
        #expect(current?["id"] == .string(mine.id) && current?["tab"] == .string(workspace.layout.activeSplitTabId ?? ""))
        // A tty no pane owns: the caller's ancestors are asked.
        #expect(try call(workspace, "getCurrentPane", #"{"tty":"/dev/ttys999","cwd":"/"}"#, caller: #"{"pid":\#(front),"cwd":"/"}"#)
            .result?["pane"]?["id"] == .string(mine.id))
        #expect(try call(workspace, "getCurrentPane", #"{"tty":null,"cwd":"/"}"#, caller: #"{"pid":\#(getpid()),"cwd":"/"}"#)
            .result?["pane"] == .null, "this test's own process is in no pane")

        // Lines as one paste, a line without its end as it is, ⌃V as a key.
        for text in ["echo a\necho b\n", "ls"] {
            _ = try call(workspace, "sendText", #"{"pane":"\#(mine.id)","text":\#(String(decoding: try JSONEncoder().encode(text), as: UTF8.self))}"#)
        }
        _ = try call(workspace, "pasteKey", #"{"pane":"\#(mine.id)"}"#)
        let sent = "\u{1B}[200~echo a\necho b\n\u{1B}[201~ls\u{16}"
        let file = try #require(keys(mine))
        for _ in 0..<100 where (try? String(contentsOf: file, encoding: .utf8)) != sent { try await Task.sleep(for: .milliseconds(50)) }
        #expect((try? String(contentsOf: file, encoding: .utf8)) == sent)

        // The agents' own tools: the pane a caller is in is its own, and what is typed is only what prints, then Return.
        let panes = await workspace.agentPaneCall("list_panes", [:], from: pid_t(front))
        #expect(panes?.failed == false && panes?.text.hasPrefix("\(mine.shortID)\t") == true && panes?.text.hasSuffix("cat\t(yours)") == true)
        #expect(await workspace.agentPaneCall("send_to_pane", ["pane": .string(mine.shortID), "text": "hi"], from: pid_t(front))?.failed == true, "its own pane")
        #expect(await workspace.agentPaneCall("send_to_pane", ["pane": .string(mine.shortID), "text": "a\u{1B}[201~\nb"], from: 0)?.failed == false)
        #expect(await workspace.agentPaneCall("send_to_pane", ["pane": .string(mine.shortID), "text": "c", "enter": false], from: 0)?.failed == false)
        let typed = sent + "\u{1B}[200~a[201~\nb\u{1B}[201~\rc"
        for _ in 0..<100 where (try? String(contentsOf: file, encoding: .utf8)) != typed { try await Task.sleep(for: .milliseconds(50)) }
        #expect((try? String(contentsOf: file, encoding: .utf8)) == typed)
        #expect(await workspace.agentPaneCall("read_pane", ["pane": .string(mine.shortID)], from: 0)?.failed == true, "never on screen in a test")
        // A pane opened beside the caller's own, typed its command; closed by its id. The caller's own is not closed.
        #expect(await workspace.agentPaneCall("open_pane", ["command": "a\nb"], from: pid_t(front))?.failed == true, "one line")
        #expect(await workspace.agentPaneCall("open_pane", [:], from: 0)?.failed == true, "beside which?")
        let opened = await workspace.agentPaneCall("open_pane", ["direction": "down", "command": "echo hi"], from: pid_t(front))
        guard case .split(let made)? = workspace.layout.root else { Issue.record("no pane opened"); return }
        let beside = try #require(made.second.sessionIds.first.flatMap { workspace.sessions[$0] })
        #expect(opened?.failed == false && opened?.text.contains("Opened pane \(beside.shortID), a terminal, beside \(mine.shortID)") == true)
        for _ in 0..<100 where (keys(beside).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "") != "echo hi\n" {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(keys(beside).flatMap { try? String(contentsOf: $0, encoding: .utf8) } == "echo hi\n")
        #expect(await workspace.agentPaneCall("close_pane", ["pane": .string(mine.shortID)], from: pid_t(front))?.failed == true, "its own")
        #expect(await workspace.agentPaneCall("close_pane", ["pane": .string(beside.shortID)], from: pid_t(front))?.failed == false)
        #expect(workspace.sessions[beside.id] == nil && workspace.layout.root?.sessionIds == [mine.id])
        // An editor on a folder or a file's folder, a page at an address: listed and closed, never read or typed into.
        let note = folder.appending(path: "note.txt").path(percentEncoded: false)
        try "hello".write(toFile: note, atomically: true, encoding: .utf8)
        #expect(await workspace.agentPaneCall("open_pane", ["path": "nothing-here"], from: pid_t(front))?.failed == true)
        #expect(await workspace.agentPaneCall("open_pane", ["path": .string(note), "address": "localhost:3000"], from: pid_t(front))?.failed == true, "one kind")
        #expect(workspace.sessions.count == 1, "nothing opened by a call refused")
        #expect(await workspace.agentPaneCall("open_pane", ["path": .string(note), "beside": .string(mine.shortID)], from: 0)?.failed == false)
        let editor = try #require(workspace.sessions.values.first { $0.editor != nil })
        for _ in 0..<100 where editor.editor?.tabs != [note] { try await Task.sleep(for: .milliseconds(50)) } // a file is read before it is a tab
        // Its folder by its name: the editor comes to call it by its real path, the links in it followed.
        #expect(editor.editor?.root.hasSuffix(folder.lastPathComponent) == true && editor.editor?.tabs == [note])
        #expect(await workspace.agentPaneCall("open_pane", ["address": "localhost:3000"], from: pid_t(front))?.failed == false)
        let web = try #require(workspace.sessions.values.first { $0.web != nil })
        let all = await workspace.agentPaneCall("list_panes", [:], from: 0)?.text ?? ""
        #expect(all.contains("\(editor.shortID)\t") && all.contains("\teditor\t") && all.contains("\(web.shortID)\t") && all.contains("\tweb page\t"), "\(all)")
        for id in [editor.shortID, web.shortID] {
            for tool in ["read_pane", "send_to_pane"] {
                #expect(await workspace.agentPaneCall(tool, ["pane": .string(id), "text": "x"], from: 0)?.text.contains("No such pane") == true, "\(tool) \(id)")
            }
            #expect(await workspace.agentPaneCall("close_pane", ["pane": .string(id)], from: 0)?.failed == false)
        }
        #expect(workspace.sessions[editor.id] == nil && workspace.sessions[web.id] == nil)
        workspace.panesAllowed = false
        for tool in Workspace.agentPaneTools {
            let refused = await workspace.agentPaneCall(tool, ["pane": .string(mine.shortID), "text": "rm -rf ~"], from: 0)
            #expect(refused?.failed == true && refused?.text.contains("Let Programs Open Panes") == true, "\(tool)")
        }
        #expect((try? String(contentsOf: file, encoding: .utf8)) == typed, "nothing typed with the switch off")
        workspace.panesAllowed = true
        #expect(await workspace.agentPaneCall("run_command", [:], from: 0) == nil, "none of these")

        let split = try call(workspace, "split", #"{"from":\#(pane(mine, in: workspace)),"direction":"right","command":["tb","it's"],"size":0.3,"tty":"\#(tty)"}"#,
                             caller: #"{"pid":\#(front),"cwd":"\#(folder.path(percentEncoded: false))"}"#)
        #expect(split.result == [:])
        guard case .split(let node)? = workspace.layout.root else { Issue.record("no split"); return }
        let new = try #require(node.second.sessionIds.first.flatMap { workspace.sessions[$0] })
        #expect(node.first.sessionIds == [mine.id] && new.args == nil)
        #expect(abs(node.ratio - 0.7) < 0.001, "the new pane has 0.3")
        // What the new shell was typed: exec and the words, quoted.
        for _ in 0..<100 where (keys(new).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "") != "exec 'tb' 'it'\\''s'\n" {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(keys(new).flatMap { try? String(contentsOf: $0, encoding: .utf8) } == "exec 'tb' 'it'\\''s'\n")
    }

    @Test func theSocketIsThisUsersAndIsNamedToEveryShell() async throws {
        // Short: a Unix socket's path has room for 104 bytes.
        let data = URL(filePath: NSTemporaryDirectory()).appending(path: "sp-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: data) }
        let workspace = Workspace(dataDir: data, keychain: .memory)
        let path = try #require(workspace.paneSocket?.path(percentEncoded: false))
        #expect(String(cString: getenv("TERM_PROGRAM")) == "soltz" && getenv("TERM_PROGRAM_VERSION") != nil)
        #expect(getenv("TMUX") == nil && getenv("REX_BLOCK") == nil)
        #expect(getenv("TERMINAL_BROWSER_TERMINAL_SOCKET").map { String(cString: $0) } == path)

        workspace.servePanes()
        #expect((try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]) as? Int == 0o600)
        let hello = #"{"id":"1","method":"hello","params":{"protocol":1},"caller":{"pid":1,"cwd":"/"}}"#
        // Answered with the switch off, and hung up on after the answer.
        let off = try #require(await Task.detached { Self.exchange(path, hello + "\n") }.value)
        #expect(off.hasSuffix("\n") && off.contains(#""methods":[]"#) && off.contains(#""id":"1""#))
        workspace.panesAllowed = true
        let on = try #require(await Task.detached { Self.exchange(path, hello + "\n") }.value)
        #expect(on.contains(#""name":"soltz""#) && on.contains("focusPane"))
        let huge = await Task.detached { Self.exchange(path, String(repeating: "a", count: 1 << 20)) }.value
        #expect(huge?.contains("megabyte") == true)

        workspace.servePanes(false)
        #expect(!FileManager.default.fileExists(atPath: path))

        // The agents' socket is the same listener, its connections kept open until the agent hangs up.
        workspace.serveAgents(true)
        let agents = try #require(workspace.agentSocket?.path(percentEncoded: false))
        let pong = await Task.detached { Self.exchange(agents, #"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\n", hangUp: true) }.value
        #expect(pong?.contains(#""id":1"#) == true && pong?.contains("result") == true)
        workspace.serveAgents(false)

        // Each line comes with the pid of the program that wrote it (the pane an agent is in is found by it): this test's.
        let server = LineServer(), told = data.appending(path: "pid.sock").path(percentEncoded: false)
        server.serve(true, at: told, failed: { Issue.record("\($0)") }) { _, pid in Data("\(pid)".utf8) }
        #expect(await Task.detached { Self.exchange(told, "who\n", hangUp: true) }.value == "\(getpid())\n")
    }

    /// One request on the socket and its answer, as terminal-browser sends it; nil unless the terminal then hangs up.
    private nonisolated static func exchange(_ path: String, _ request: String, hangUp: Bool = false) -> String? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0, write(fd, request, request.utf8.count) == request.utf8.count else { return nil }
        if hangUp { shutdown(fd, SHUT_WR) }
        var answer = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else { break }
            answer.append(contentsOf: buffer[..<count])
        }
        return String(decoding: answer, as: UTF8.self)
    }
}
