// SPDX-License-Identifier: AGPL-3.0-only
import Darwin
import Foundation

/// The process in front in a local shell's terminal (`TerminalSession.front`), as the system has it: the folder it is
/// in and the words it was started with. The shell tells where it is only at a prompt (OSC 7), so under an agent
/// started as `cd there && agent` the terminal still has the folder of before.
struct Front: Sendable {
    let pid: pid_t
    var folder: String?
    var argv: [String] = [] {
        didSet { agent = Self.agent(in: argv) }
    }
    /// The agent this is, by the name it is started with: the program, or the script a runtime was given.
    private(set) var agent: String?

    init?(pid: pid_t) {
        self.pid = pid
        var paths = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, size) == size {
            folder = withUnsafeBytes(of: &paths.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        // KERN_PROCARGS2: the count of the words, the program's path, zeros, then the words, a zero after each.
        var name = [CTL_KERN, KERN_PROCARGS2, pid], length = 0
        if sysctl(&name, 3, nil, &length, nil, 0) == 0 {
            var bytes = [UInt8](repeating: 0, count: length)
            if sysctl(&name, 3, &bytes, &length, nil, 0) == 0, length > 4 {
                let count = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
                let afterPath = bytes[4..<length].drop { $0 != 0 }.drop { $0 == 0 }
                argv = afterPath.split(separator: 0, maxSplits: max(count, 1), omittingEmptySubsequences: false)
                    .prefix(count).map { String(decoding: $0, as: UTF8.self) }
            }
        }
        if folder == nil, argv.isEmpty { return nil }
        agent = Self.agent(in: argv)
    }

    static func agent(in argv: [String]) -> String? {
        let words = argv.map { URL(filePath: $0).lastPathComponent }
        guard let program = words.first else { return nil }
        if resumes[program] != nil { return program }
        // `node --a-flag /opt/homebrew/bin/gemini`: the script is the first word that is no flag.
        guard runtimes.contains(program), let script = words.dropFirst().first(where: { !$0.hasPrefix("-") }),
              resumes[script] != nil else { return nil }
        return script
    }

    private static let runtimes: Set = ["node", "bun", "deno", "python", "python3"]

    /// The agent's own id of the conversation it has open, where the agent tells: Claude Code writes it down by
    /// process, in `~/.claude/sessions/<pid>.json`; Antigravity holds a lock named by it, `presence/<id>.lock` (its
    /// subagents' conversations are open in the same process, unlocked). Nil for the others, which come back to
    /// their latest.
    var conversation: String? {
        switch agent {
        case "claude":
            let file = URL.homeDirectory.appending(path: ".claude/sessions/\(pid).json")
            guard let data = try? Data(contentsOf: file),
                  let told = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            return told["sessionId"] as? String
        case "agy":
            return Self.openFiles(of: pid).lazy.map { URL(filePath: $0) }
                .first { $0.pathExtension == "lock" && $0.path.contains("/antigravity-cli/presence/") }?
                .deletingPathExtension().lastPathComponent
        default:
            return nil
        }
    }

    /// The files a process of this user has open, by path.
    static func openFiles(of pid: pid_t) -> [String] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        var open = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &open, size)
        return open.prefix(max(0, Int(filled)) / MemoryLayout<proc_fdinfo>.stride).compactMap { descriptor in
            guard descriptor.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return nil }
            var file = vnode_fdinfowithpath()
            let whole = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &file, whole) == whole else { return nil }
            return withUnsafeBytes(of: &file.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }

    /// What starts an agent on one conversation, its id after it: each pane then has its own again, where
    /// `resumes` would give every pane of a folder that folder's latest.
    static let resumesOne = ["claude": "claude --resume ", "agy": "agy --conversation "]

    /// The word that starts an agent asking no permission for what it does. An agent started with it comes back
    /// with it (`unasked`); one started without never gets it.
    static let unaskedFlags = ["agy": "--dangerously-skip-permissions"]

    /// This agent was started to ask no permission.
    var unasked: Bool { agent.flatMap { Self.unaskedFlags[$0] }.map(argv.contains) ?? false }

    /// What a reopened shell is typed for the agent that was in it: the conversation it had, where the agent has
    /// ids, else its latest, and asking no permission if it did not before. Nothing of the id as it was written
    /// down is typed, only a UUID's own letters.
    static func resume(_ agent: String, conversation: String?, unasked: Bool = false,
                       among resumes: [String: String] = resumes) -> String? {
        guard var command = resumes[agent] else { return nil }
        if let id = conversation.flatMap(UUID.init(uuidString:)), let one = resumesOne[agent] {
            command = one + id.uuidString.lowercased()
        }
        if unasked, let flag = unaskedFlags[agent] { command += " " + flag }
        return command
    }

    /// What starts each agent where it left off in the folder it is started in, without asking which conversation.
    /// Only these are ever typed into a reopened shell (`Workspace.reopen`): the file names an agent, not a command.
    /// Each is the agent's own latest: most keep that by folder; Copilot's falls back to, and Goose's is, the latest
    /// anywhere. Amp and Cline have no such command and are not here.
    static let resumes = [
        "claude": "claude --continue",
        "codex": "codex resume --last",
        "gemini": "gemini --resume",
        "agy": "agy --continue", // Antigravity, which Gemini CLI became
        "qwen": "qwen --continue",
        "opencode": "opencode --continue",
        "cursor-agent": "cursor-agent --continue",
        "copilot": "copilot --continue",
        "droid": "droid --resume --last",
        "pi": "pi --continue",
        "kiro-cli": "kiro-cli chat --resume",
        "kilo": "kilo --continue",
        "crush": "crush --continue",
        "goose": "goose session --resume",
        "aider": "aider --restore-chat-history",
    ]
}
