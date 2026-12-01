// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Soltz

/// Soltz's server given to the agents' settings and taken back, in a home folder of the test's own.
struct AgentSetupTests {
    let home = FileManager.default.temporaryDirectory.appending(path: "soltz-agents-\(UUID().uuidString)")
    let socket = "/Users/someone/Library/Application Support/Soltz/mcp.sock"

    func write(_ path: String, _ text: String) throws {
        let file = home.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    func text(_ path: String) -> String? { try? String(contentsOf: home.appending(path: path), encoding: .utf8) }

    func servers(_ path: String) -> [String: Any]? {
        (try? Data(contentsOf: home.appending(path: path)))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["mcpServers"] as? [String: Any]
    }

    @Test func eachAgentFoundIsGivenTheServerAndHasItTakenBackWithNothingElseOfItsSettingsChanged() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write(".gemini/settings.json", #"{"hooks": {"AfterAgent": []}, "mcpServers": {}}"#)
        try write(".cursor/mcp.json", #"{"mcpServers": {"other": {"command": "x"}}}"#)
        try write(".config/opencode/opencode.json", #"{"$schema": "https://opencode.ai/config.json", "mcp": {"context7": {"type": "remote"}}}"#)
        for folder in [".gemini/config", ".pi/agent", ".factory", ".codeium/windsurf", "Library/Application Support/Code/User", ".copilot"] {
            try FileManager.default.createDirectory(at: home.appending(path: folder), withIntermediateDirectories: true)
        }
        let codex = "model = \"o4\"\n\n[mcp_servers.context7]\ncommand = \"npx\"\n\n[profiles.fast]\nmodel = \"mini\"\n"
        try write(".codex/config.toml", codex)

        let set = AgentSetup.apply(true, socket: socket, home: home, claude: nil)
        #expect(Set(set) == Set(AgentSetup.Agent.allCases).subtracting([.claude]), "Claude Code only through its own command, absent here")
        let vscode = (try? JSONSerialization.jsonObject(with: Data(contentsOf: home.appending(path: "Library/Application Support/Code/User/mcp.json")))) as? [String: Any]
        #expect(((vscode?["servers"] as? [String: Any])?["soltz"] as? [String: Any])?["type"] as? String == "stdio", "VS Code's own table and kind")
        #expect((servers(".copilot/mcp-config.json")?["soltz"] as? [String: Any])?["tools"] as? [String] == ["*"])
        let opencode = (try? JSONSerialization.jsonObject(with: Data(contentsOf: home.appending(path: ".config/opencode/opencode.json")))) as? [String: Any]
        let mcp = opencode?["mcp"] as? [String: Any]
        #expect((mcp?["soltz"] as? [String: Any])?["command"] as? [String] == ["/usr/bin/nc", "-U", socket] && mcp?["context7"] != nil,
                "OpenCode's own shape, under its own table, beside its other servers")
        for file in [".gemini/settings.json", ".gemini/config/mcp_config.json", ".cursor/mcp.json", ".pi/agent/mcp.json", ".factory/mcp.json",
                     ".codeium/windsurf/mcp_config.json", ".copilot/mcp-config.json"] {
            let soltz = servers(file)?["soltz"] as? [String: Any]
            #expect(soltz?["command"] as? String == "/usr/bin/nc" && soltz?["args"] as? [String] == ["-U", socket], "\(file)")
        }
        #expect(servers(".cursor/mcp.json")?["other"] != nil, "another server stays")
        #expect(text(".gemini/settings.json")?.contains("AfterAgent") == true, "the rest of the file stays")
        let toml = text(".codex/config.toml") ?? ""
        #expect(toml.hasPrefix(codex.trimmingCharacters(in: .newlines)) && toml.contains("[mcp_servers.soltz]\ncommand = \"/usr/bin/nc\"\nargs = [\"-U\", \"\(socket)\"]"))

        // Given twice is given once, and an agent that has it is not written again (a launch while it is on).
        let before = try FileManager.default.attributesOfItem(atPath: home.appending(path: ".cursor/mcp.json").path(percentEncoded: false))[.modificationDate] as? Date
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: home.appending(path: ".cursor/mcp.json").path(percentEncoded: false))
        _ = AgentSetup.apply(true, socket: socket, home: home, claude: nil)
        let after = try FileManager.default.attributesOfItem(atPath: home.appending(path: ".cursor/mcp.json").path(percentEncoded: false))[.modificationDate] as? Date
        #expect(before != nil && after == Date(timeIntervalSince1970: 1_000_000), "not written again")
        #expect(text(".codex/config.toml")?.components(separatedBy: "[mcp_servers.soltz]").count == 2)

        #expect(AgentSetup.apply(false, socket: socket, home: home, claude: nil).isEmpty)
        #expect(servers(".gemini/settings.json")?["soltz"] == nil && servers(".cursor/mcp.json")?["other"] != nil)
        #expect(text(".config/opencode/opencode.json")?.contains("soltz") == false)
        #expect(text(".codex/config.toml") == codex, "Codex's file is as it was")
    }

    @Test func anAgentNotThereIsGivenNothingAndAFileThatIsNotItsKindIsLeftAlone() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write(".cursor/mcp.json", "{ not json")
        #expect(AgentSetup.apply(true, socket: socket, home: home, claude: nil).isEmpty)
        #expect(text(".cursor/mcp.json") == "{ not json")
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: ".gemini").path(percentEncoded: false)), "no folder made for an agent not installed")
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: ".codex").path(percentEncoded: false)))
        try FileManager.default.createDirectory(at: home.appending(path: ".config"), withIntermediateDirectories: true)
        _ = AgentSetup.apply(true, socket: socket, home: home, claude: nil)
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: ".config/opencode").path(percentEncoded: false)),
                "~/.config is everyone's: no OpenCode file without OpenCode's folder")
    }
}
