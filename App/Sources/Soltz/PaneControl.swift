// SPDX-License-Identifier: AGPL-3.0-only
import Darwin
import Foundation
import SoltzModel
import SoltzWorkspace

/// terminal-browser (a browser drawn in the terminal) opening itself in a pane beside the user, sending text to an
/// agent's pane and moving the keys between them, while Settings allows it: its own terminal socket protocol
/// (its README, "Implementing the API in your terminal"), on `terminal-browser.sock` in the data folder, which local
/// shells are told of in `TERMINAL_BROWSER_TERMINAL_SOCKET`. One request a connection, one JSON object a line each
/// way. Only local terminal panes in a tab are listed or acted on: a program on this Mac never reaches a host's
/// session, a files pane or a floating one through it.
extension Workspace {
    nonisolated static let terminalSocketVariable = "TERMINAL_BROWSER_TERMINAL_SOCKET"

    /// What other terminals tell their programs. Left in Soltz's environment by the one it was started from, a program
    /// in a pane here would drive that terminal instead.
    nonisolated static let foreignTerminal = [
        "TMUX", "TMUX_PANE", "KITTY_WINDOW_ID", "KITTY_LISTEN_ON", "KITTY_PID", "WEZTERM_PANE", "ITERM_SESSION_ID",
        "GHOSTTY_RESOURCES_DIR", "GHOSTTY_BIN_DIR", "REX_BLOCK", "REX_SESSION", "REX_BIN_DIR", "HERDR_PANE_ID",
        "HERDR_SOCKET_PATH", "CMUX_SURFACE_ID", "SUPACODE_SURFACE_ID", "VSCODE_INJECTION", terminalSocketVariable,
    ]

    /// What a program in a local shell is told of the terminal it is in, set on the app's own environment at launch,
    /// before any shell starts: every local shell has that environment whole (Soltz Shells is handed it with each
    /// one). The socket is named whether or not Settings lets programs open panes, and always answered: given a
    /// socket that nothing answers, terminal-browser does not open at all, even in its own pane.
    nonisolated static func takeTerminalEnvironment(socket: URL) {
        for name in foreignTerminal { unsetenv(name) }
        setenv("TERM_PROGRAM", "soltz", 1)
        setenv("TERM_PROGRAM_VERSION", Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0", 1)
        setenv(terminalSocketVariable, socket.path(percentEncoded: false), 1)
    }

    /// Served for as long as the app runs (`false`: a test's end). While Settings' "Let Programs Open Panes" is off
    /// (`panesAllowed`) `hello` names no method, so terminal-browser opens in its own pane and splits none, and every
    /// other method is refused; a shell opened before the switch was turned on has the socket all the same.
    func servePanes(_ on: Bool = true) {
        guard let path = paneSocket?.path(percentEncoded: false) else { return }
        let tooLong = try? JSONEncoder().encode(["id": "", "error": ["message": "A request is one line of JSON under a megabyte."]] as JSONObject)
        paneServer.serve(on, at: path, tooLong: tooLong, once: true, failed: { [weak self] in
            // Named and not answered, the socket would stop terminal-browser opening even in its own pane. A data folder
            // too deep for a socket's path (104 bytes, as a test run's is) is said only to a user who asked for it.
            unsetenv(Self.terminalSocketVariable)
            if self?.panesAllowed == true { self?.failure = Failure(title: "Couldn’t Let Programs Open Panes", message: $0) }
        }) { [weak self] line in
            await self?.paneReply(to: line)
        }
    }

    /// The answer to one request, as a line of JSON: `{"id", "result"}` or `{"id", "error": {"message"}}`.
    func paneReply(to line: Data) -> Data {
        let request = try? JSONDecoder().decode(JSONObject.self, from: line)
        var answer: JSONObject = ["id": request?["id"]?.string.map(JSONValue.string) ?? ""]
        do throws(PaneRefusal) {
            guard let request else { throw PaneRefusal("A request is one JSON object a line.") }
            answer["result"] = .object(try paneResult(request["method"]?.string, request["params"] ?? [:], caller: request["caller"] ?? [:]))
        } catch {
            answer["error"] = ["message": .string(error.message)]
        }
        return (try? JSONEncoder().encode(answer)) ?? Data()
    }

    nonisolated static let paneMethods = ["getCurrentPane", "split", "listPanes", "neighbor", "sendText", "pasteKey", "focusPane"]

    private func paneResult(_ method: String?, _ params: JSONValue, caller: JSONValue) throws(PaneRefusal) -> JSONObject {
        guard panesAllowed || method == "hello" else {
            throw PaneRefusal("Soltz isn't letting programs open panes: turn on Settings › Let Programs Open Panes")
        }
        switch method {
        case "hello":
            return ["name": "soltz", "methods": .array(panesAllowed ? Self.paneMethods.map(JSONValue.string) : [])]
        case "getCurrentPane":
            let panes = localPanes.map { (pane: $0, tty: $0.session.tty) }
            // The caller may be under a pty no pane owns (a multiplexer, an agent's wrapper): its ancestors are asked
            // then, and the pane is the one whose terminal comes first among them.
            var ttys = params["tty"]?.string.map { [$0] } ?? []
            if case .int(let pid)? = caller["pid"], let pid = pid_t(exactly: pid) { ttys += TerminalSession.ancestry(of: pid).compactMap(TerminalSession.tty(of:)) }
            let found = ttys.lazy.compactMap { tty in panes.first { $0.tty == tty }?.pane }.first
            return ["pane": found.map(Self.json) ?? .null]
        case "listPanes":
            return ["panes": .array(localPanes.map { pane in
                let front = pane.session.front
                return ["id": .string(pane.session.id), "tab": .string(pane.tab.id), "tty": nullable(pane.session.tty),
                        "command": nullable(front.flatMap { $0.argv.isEmpty ? nil : $0.argv.joined(separator: " ") })]
            })]
        case "neighbor":
            let pane = try localPane(params["from"]?["id"]), side = try Self.side(params["direction"])
            return ["pane": neighbor(of: pane.leaf, in: pane.tab, side).map(Self.json) ?? .null]
        case "split":
            try split(params, cwd: caller["cwd"]?.string)
            return [:]
        case "sendText":
            let pane = try localPane(params["pane"])
            guard let text = params["text"]?.string else { throw PaneRefusal("sendText takes a text.") }
            // As terminal-browser's own terminals send it: lines as one paste, so a line's end does not send it early.
            if text.unicodeScalars.contains("\n") {
                pane.session.send(Data(("\u{1B}[200~" + text.replacingOccurrences(of: "\u{1B}[201~", with: "") + "\u{1B}[201~").utf8))
            } else if !text.isEmpty {
                pane.session.send(Data(text.utf8))
            }
            return [:]
        case "pasteKey":
            // A key, not a paste: an agent reads the clipboard's picture when it sees ⌃V.
            try localPane(params["pane"]).session.send(Data([0x16]))
            return [:]
        case "focusPane":
            reveal(try localPane(params["pane"]).session.id)
            return [:]
        case let other:
            throw PaneRefusal("Soltz has no method \(other ?? "(none)").")
        }
    }

    private static func json(_ pane: (session: TerminalSession, tab: SplitTab, leaf: LeafNode)) -> JSONValue {
        ["id": .string(pane.session.id), "tab": .string(pane.tab.id)]
    }

    /// Every local terminal pane in a tab, in strip order: a shell on this Mac, never a host's session (it has
    /// `args` or a saved host from before it connects), a files pane or a floating one.
    private var localPanes: [(session: TerminalSession, tab: SplitTab, leaf: LeafNode)] {
        tabs.flatMap { tab in
            tab.root.leaves.compactMap { leaf in
                sessions[leaf.sessionId].flatMap { $0.args == nil && $0.hostID == nil && !$0.showsFiles && $0.web == nil && $0.editor == nil ? ($0, tab, leaf) : nil }
            }
        }
    }

    private func localPane(_ id: JSONValue?) throws(PaneRefusal) -> (session: TerminalSession, tab: SplitTab, leaf: LeafNode) {
        guard let id = id?.string, let pane = localPanes.first(where: { $0.session.id == id }) else {
            throw PaneRefusal("No such pane: \(id?.string ?? "none given"). Only Soltz’s local terminal panes are.")
        }
        return pane
    }

    private static func side(_ direction: JSONValue?) throws(PaneRefusal) -> SplitPosition {
        switch direction?.string {
        case "left": .left
        case "right": .right
        case "up": .top
        case "down": .bottom
        default: throw PaneRefusal("direction is right, left, down or up.")
        }
    }

    /// The pane next to `leaf` on that side in its tab: of those whose edge touches it there, the one alongside it
    /// the most. Nil for none, or for one that is not a local terminal.
    private func neighbor(of leaf: LeafNode, in tab: SplitTab, _ side: SplitPosition) -> (session: TerminalSession, tab: SplitTab, leaf: LeafNode)? {
        let area = paneArea == .zero ? CGSize(width: 1000, height: 1000) : paneArea
        let frames = PaneLayout(tab.root, in: CGRect(origin: .zero, size: area)).panes
        guard let from = frames.first(where: { $0.leaf.id == leaf.id })?.frame else { return nil }
        func alongside(_ other: CGRect) -> CGFloat {
            side == .left || side == .right ? min(from.maxY, other.maxY) - max(from.minY, other.minY)
                : min(from.maxX, other.maxX) - max(from.minX, other.minX)
        }
        let touching = frames.filter { pane in
            let gap = switch side {
            case .left: from.minX - pane.frame.maxX
            case .right: pane.frame.minX - from.maxX
            case .top: from.minY - pane.frame.maxY
            case .bottom: pane.frame.minY - from.maxY
            }
            return pane.leaf.id != leaf.id && gap > -0.5 && gap < paneGap + 0.5 && alongside(pane.frame) > 0
        }
        guard let id = touching.max(by: { alongside($0.frame) < alongside($1.frame) })?.leaf.id else { return nil }
        return localPanes.first { $0.leaf.id == id }
    }

    /// A new local shell on that side of the pane, in the caller's folder (else that pane's), typed `exec` and the
    /// command: the pane closes when the command ends. `size` is the new pane's share of the place the two have.
    private func split(_ params: JSONValue, cwd: String?) throws(PaneRefusal) {
        let source = try localPane(params["from"]?["id"]), side = try Self.side(params["direction"])
        let words = params["command"]?.array ?? []
        let command = words.compactMap(\.string)
        // A line's end would run what follows it as a command of its own; a NUL ends the argument early.
        guard !command.isEmpty, command.count == words.count,
              !command.contains(where: { $0.unicodeScalars.contains { "\0\n\r".unicodeScalars.contains($0) } }) else {
            throw PaneRefusal("command is a list of strings, not empty, without a NUL or a line's end.")
        }
        var size: Double?
        switch params["size"] {
        case nil, .null?: break
        case .double(let share)?: size = share
        case .int(let share)?: size = Double(share)
        default: throw PaneRefusal("size is a number or null.")
        }
        if let size, !(size > 0 && size < 1) { throw PaneRefusal("size is a share of the place, between 0 and 1.") }

        layout.activateSplitTab(source.tab.id)
        layout.setActivePane(source.leaf.id)
        let pane = newLocalTerminal(.beside(side), in: cwd ?? source.session.front?.folder ?? source.session.cwd,
                                    typing: Self.execLine(command))
        // The store keeps a divider between a tenth and nine tenths. A split that opened a tab of its own has none.
        if let size, let root = layout.root, let leaf = root.findLeaf(session: pane.id), let parent = Self.parent(of: leaf, in: root) {
            layout.setRatio(parent.id, parent.first == .leaf(leaf) ? size : 1 - size)
        }
    }

    /// What the new shell is typed: the command in place of the shell, each word quoted for a POSIX shell.
    nonisolated static func execLine(_ command: [String]) -> String {
        "exec " + command.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    }

    private static func parent(of leaf: LeafNode, in node: PaneNode) -> SplitNode? {
        guard case .split(let split) = node else { return nil }
        if split.first == .leaf(leaf) || split.second == .leaf(leaf) { return split }
        return parent(of: leaf, in: split.first) ?? parent(of: leaf, in: split.second)
    }
}

struct PaneRefusal: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

extension TerminalSession {
    /// The terminal device of a local shell's pty (`/dev/ttys012`), as its process in front has it; nil for a host's
    /// session and before the shell is open.
    var tty: String? {
        guard args == nil, let pid = coreSession?.foreground() else { return nil }
        return Self.tty(of: pid_t(pid))
    }

    nonisolated static func tty(of pid: pid_t) -> String? {
        guard let info = process(pid), info.kp_eproc.e_tdev != -1, let name = devname(info.kp_eproc.e_tdev, S_IFCHR) else { return nil }
        let device = String(cString: name)
        return device == "??" ? nil : "/dev/" + device
    }

    /// `pid` and its parents up to launchd, nearest first.
    nonisolated static func ancestry(of pid: pid_t) -> [pid_t] {
        var chain: [pid_t] = []
        var next = pid
        while next > 1, chain.count < 64, let info = process(next) {
            chain.append(next)
            next = info.kp_eproc.e_ppid
        }
        return chain
    }

    private nonisolated static func process(_ pid: pid_t) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }
}
