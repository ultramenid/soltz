// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Settings' "Use Connected Hosts" given to the agents on this Mac: turned on, Soltz's server (`nc -U` on the socket,
/// `Agents.swift`) is added to each agent found, turned off it is taken out again. An agent loads tools only from its
/// own settings, never from the terminal it runs in, so this is what lets one told "use host X" reach it. Only the
/// entry called `soltz` is ever written or removed; a file that cannot be read as what it should be is left alone.
/// Done when the switch is turned and at each launch while it is on, so an agent installed since, or one Soltz has
/// learnt since, gets it too; an agent that has it already is not touched. Never in a test run.
enum AgentSetup {
    static let entry = "soltz"

    /// The agents whose settings it knows, where they keep them under `home`.
    enum Agent: String, CaseIterable, Sendable {
        case claude = "Claude Code", codex = "Codex", gemini = "Gemini CLI", antigravity = "Antigravity", cursor = "Cursor"
        case opencode = "OpenCode", pi = "Pi", droid = "Droid", windsurf = "Windsurf", vscode = "VS Code"
        case copilot = "Copilot CLI"

        /// The JSON file and the table of servers in it, for those that keep one Soltz may edit.
        func json(in home: URL) -> (file: URL, table: String)? {
            switch self {
            case .gemini: (home.appending(path: ".gemini/settings.json"), "mcpServers")
            case .antigravity: (home.appending(path: ".gemini/config/mcp_config.json"), "mcpServers")
            case .cursor: (home.appending(path: ".cursor/mcp.json"), "mcpServers")
            case .opencode: (home.appending(path: ".config/opencode/opencode.json"), "mcp")
            case .pi: (home.appending(path: ".pi/agent/mcp.json"), "mcpServers")
            case .droid: (home.appending(path: ".factory/mcp.json"), "mcpServers")
            case .windsurf: (home.appending(path: ".codeium/windsurf/mcp_config.json"), "mcpServers")
            case .vscode: (home.appending(path: "Library/Application Support/Code/User/mcp.json"), "servers")
            case .copilot: (home.appending(path: ".copilot/mcp-config.json"), "mcpServers")
            case .claude, .codex: nil
            }
        }

        /// Soltz's server as this agent writes one: OpenCode's is a local command in one list, Droid and VS Code
        /// name its kind, Copilot CLI its kind and the tools it may use.
        func server(_ socket: String) -> [String: Any] {
            let args = ["-U", socket]
            switch self {
            case .opencode: return ["type": "local", "command": ["/usr/bin/nc"] + args, "enabled": true]
            case .droid, .vscode: return ["type": "stdio", "command": "/usr/bin/nc", "args": args]
            case .copilot: return ["type": "local", "command": "/usr/bin/nc", "args": args, "tools": ["*"]]
            default: return ["command": "/usr/bin/nc", "args": args]
            }
        }
    }

    /// Adds Soltz's server to every agent found under `home` that lacks it, or takes it out of every one that has it;
    /// the agents set up after. Claude Code's is changed by its own command (`claude mcp`, its file being written by
    /// every session of it).
    static func apply(_ on: Bool, socket: String, home: URL, claude: URL?) -> [Agent] {
        let present = Set(configured(home: home, claude: claude))
        for agent in Agent.allCases where present.contains(agent) != on {
            switch agent {
            case .claude:
                guard let claude else { continue }
                run(claude, on ? ["mcp", "add", "--scope", "user", entry, "--", "/usr/bin/nc", "-U", socket]
                    : ["mcp", "remove", "--scope", "user", entry])
            case .codex:
                editCodex(home.appending(path: ".codex/config.toml"), on ? socket : nil)
            default:
                guard let json = agent.json(in: home) else { continue }
                editJSON(json.file, json.table, on ? agent.server(socket) : nil)
            }
        }
        return configured(home: home, claude: claude)
    }

    /// The agents Soltz's server is in now.
    static func configured(home: URL, claude: URL?) -> [Agent] {
        Agent.allCases.filter { agent in
            switch agent {
            case .claude:
                // Read, never written here: Claude Code keeps its user-wide servers at the top of this file.
                guard claude != nil, let object = read(home.appending(path: ".claude.json")) else { return false }
                return (object["mcpServers"] as? [String: Any])?[entry] != nil
            case .codex:
                return (try? String(contentsOf: home.appending(path: ".codex/config.toml"), encoding: .utf8))?
                    .components(separatedBy: "\n").contains(codexHeader) == true
            default:
                guard let json = agent.json(in: home), let object = read(json.file) else { return false }
                return (object[json.table] as? [String: Any])?[entry] != nil
            }
        }
    }

    /// Claude Code's command, where its installers put it: an app's PATH is not the shell's.
    static func claudeCommand(home: URL) -> URL? {
        ["\(home.path(percentEncoded: false))/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
         "\(home.path(percentEncoded: false))/.claude/local/claude"]
            .map { URL(filePath: $0) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path(percentEncoded: false)) }
    }

    // MARK: - Files

    private static func read(_ file: URL) -> [String: Any]? {
        (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// `<table>.soltz` set to `server`, or removed (nil). A file that is there but not a JSON object is left as it is;
    /// one not there is made only in a folder its agent made, and only to add.
    static func editJSON(_ file: URL, _ table: String, _ server: [String: Any]?) {
        let exists = FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        var object: [String: Any]
        if exists {
            guard let read = read(file) else { return }
            object = read
        } else {
            var isFolder: ObjCBool = false
            guard server != nil, FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path(percentEncoded: false), isDirectory: &isFolder),
                  isFolder.boolValue else { return }
            object = [:]
        }
        var servers = object[table] as? [String: Any] ?? [:]
        guard servers[entry] != nil || server != nil else { return } // nothing to take out: the file is not touched
        servers[entry] = server
        object[table] = servers
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        try? (data + Data("\n".utf8)).write(to: file, options: .atomic)
    }

    static let codexHeader = "[mcp_servers.\(entry)]"

    /// Codex's TOML: Soltz's table, from its header to the next table's, taken out, and put back at the end to add.
    /// Only a file that is there: Codex makes it.
    static func editCodex(_ file: URL, _ socket: String?) {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        var lines = text.components(separatedBy: "\n")
        if let start = lines.firstIndex(of: codexHeader) {
            let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("[") } ?? lines.endIndex
            lines.removeSubrange(start..<end)
        } else if socket == nil {
            return
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        if let socket {
            let quoted = socket.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            lines += ["", codexHeader, "command = \"/usr/bin/nc\"", "args = [\"-U\", \"\(quoted)\"]"]
        }
        try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    @discardableResult
    private static func run(_ command: URL, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = command
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
