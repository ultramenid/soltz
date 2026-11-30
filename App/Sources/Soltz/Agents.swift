// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Network
import SoltzCore
import SoltzModel

/// Agents on this Mac using the hosts connected here, while Settings allows it: a Model Context Protocol server on a
/// Unix socket in the data folder (`agentSocket`). One JSON-RPC message a line, which is MCP's stdio framing, so
/// `nc -U <socket>` is the whole command an agent is given. It runs a command over a connection the user has open
/// and nothing else: it opens no connection, answers no host-key question and reads nothing from the vault.
extension Workspace {
    /// The protocol version whose every request names it, and the older ones that begin with `initialize`.
    nonisolated static let agentProtocol = "2026-07-28"
    nonisolated static let agentHandshakes = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    nonisolated static let agentInfo: JSONValue = [
        "name": "soltz",
        "version": .string(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"),
    ]

    nonisolated static let agentTools: JSONValue = [
        [
            "name": "list_hosts",
            "description": "The hosts connected in Soltz now, one a line: the name run_command takes, a tab, its address. A host that is not listed has no tab open in Soltz; only the user opens one.",
            "inputSchema": ["type": "object", "properties": [:]],
        ],
        [
            "name": "run_command",
            "description": "Runs a shell command on a host connected in Soltz, over its SSH connection, and returns what it printed and its exit status. Every call is a new shell without a terminal: it takes no input, and a cd or a variable does not carry over to the next call.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "host": ["type": "string", "description": "A name or an address from list_hosts."],
                    "command": ["type": "string", "description": "The command line, for the host's shell."],
                    "timeout_seconds": ["type": "integer", "description": "How long to wait for it to end: 60 unless given, 600 at most."],
                ],
                "required": ["host", "command"],
            ],
        ],
    ]

    // MARK: - The socket

    /// Dedicated utility queue for the MCP Unix socket and client connections so I/O stays off the main thread.
    nonisolated static let agentQueue = DispatchQueue(label: "app.soltz.agents", qos: .utility)

    /// Settings' switch, and at launch what it was left at.
    func serveAgents(_ on: Bool) {
        guard on != (agentListener != nil), let path = agentSocket?.path(percentEncoded: false) else { return }
        agentListener?.cancel()
        agentListener = nil
        for connection in agentConnections.values { connection.cancel() }
        agentConnections.removeAll()
        unlink(path) // the last run's, or the one just closed
        guard on else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: path)
        do {
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: chmod(path, 0o600) // this user's programs only
                case .failed(let error):
                    let message = error.localizedDescription
                    Task { @MainActor [weak self] in
                        self?.failure = Failure(title: "Couldn’t Let Agents In", message: message)
                    }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in self?.serve(connection) }
            }
            listener.start(queue: Self.agentQueue)
            agentListener = listener
        } catch {
            failure = Failure(title: "Couldn’t Let Agents In", message: error.localizedDescription)
        }
    }

    /// One agent's connection: each line answered when its work is done, a slow command holding up no other, and
    /// closed once the agent has hung up and the last answer is sent.
    private func serve(_ connection: NWConnection) {
        let token = ObjectIdentifier(connection)
        agentConnections[token] = connection
        let (lines, feed) = AsyncStream.makeStream(of: Data.self)
        connection.start(queue: Self.agentQueue)
        Self.read(connection, after: Data(), into: feed)
        Task.detached(priority: .utility) { [weak self] in
            await withTaskGroup(of: Void.self) { answers in
                for await line in lines {
                    answers.addTask {
                        guard var reply = await self?.agentReply(to: line) else { return }
                        reply.append(0x0A)
                        await withCheckedContinuation { sent in
                            connection.send(content: reply, completion: .contentProcessed { _ in sent.resume() })
                        }
                    }
                }
            }
            connection.cancel()
            await MainActor.run { [weak self] in _ = self?.agentConnections.removeValue(forKey: token) }
        }
    }

    private nonisolated static func read(_ connection: NWConnection, after buffered: Data, into feed: AsyncStream<Data>.Continuation) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, ended, error in
            var buffer = buffered
            if let data, !data.isEmpty { buffer.append(data) }
            var start = buffer.startIndex
            while let end = buffer[start...].firstIndex(of: 0x0A) {
                feed.yield(Data(buffer[start..<end]))
                start = buffer.index(after: end)
            }
            if start > buffer.startIndex {
                buffer = start < buffer.endIndex ? Data(buffer[start...]) : Data()
            }
            // A megabyte without a line's end is no request.
            guard !ended, error == nil, buffer.count < 1 << 20 else { return feed.finish() }
            read(connection, after: buffer, into: feed)
        }
    }

    // MARK: - The protocol

    /// The answer to one message, as a line of JSON; nil for what asks for none (a notification, or no request at all).
    nonisolated func agentReply(to line: Data) async -> Data? {
        guard let request = try? JSONDecoder().decode(JSONObject.self, from: line), let id = request["id"], id != .null,
              let method = request["method"]?.string else { return nil }
        let params = request["params"] ?? [:]
        var reply: JSONObject = ["jsonrpc": "2.0", "id": id]
        if let asked = params["_meta"]?["io.modelcontextprotocol/protocolVersion"]?.string, asked != Self.agentProtocol {
            let data: JSONValue = ["supported": [.string(Self.agentProtocol)], "requested": .string(asked)]
            reply["error"] = ["code": -32022, "message": "Unsupported protocol version", "data": data]
        } else if var result = await agentResult(of: method, params) {
            result["resultType"] = "complete"
            result["_meta"] = ["io.modelcontextprotocol/serverInfo": Self.agentInfo]
            reply["result"] = .object(result)
        } else {
            reply["error"] = ["code": -32601, "message": .string("Method not found: \(method)")]
        }
        return try? JSONEncoder().encode(reply)
    }

    private nonisolated func agentResult(of method: String, _ params: JSONValue) async -> JSONObject? {
        let capabilities: JSONValue = ["tools": [:]]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"]?.string ?? ""
            let version = Self.agentHandshakes.contains(asked) ? asked : Self.agentHandshakes[0]
            return ["protocolVersion": .string(version), "capabilities": capabilities, "serverInfo": Self.agentInfo]
        case "server/discover":
            return ["supportedVersions": [.string(Self.agentProtocol)], "capabilities": capabilities, "ttlMs": 3_600_000, "cacheScope": "private"]
        case "ping":
            return [:]
        case "tools/list":
            return ["tools": Self.agentTools, "ttlMs": 3_600_000, "cacheScope": "private"]
        case "tools/call":
            let (text, failed) = await agentCall(params["name"]?.string ?? "", params["arguments"] ?? [:])
            return ["content": [["type": "text", "text": .string(text)]], "isError": .bool(failed)]
        default:
            return nil
        }
    }

    // MARK: - The tools

    /// The hosts an agent may use: each with a session connected now, under its sidebar name (a Quick Connect
    /// host's is its address).
    var agentHosts: [(name: String, address: String, via: TerminalSession)] {
        var listed = Set<String>()
        return sessions.values.sorted { $0.id < $1.id }.compactMap { session in
            guard let key = liveKey(of: session), let args = session.args, session.isAttached, !session.ended,
                  listed.insert(key).inserted else { return nil }
            let address = "\(args["username"]?.string ?? "")@\(args["host"]?.string ?? "")"
            return (session.hostID == nil ? address : name(of: key), address, session)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func agentHostSnapshot() -> [(name: String, address: String, session: Session?)] {
        agentHosts.map { ($0.name, $0.address, $0.via.coreSession) }
    }

    /// What a tool says, and whether that is a failure.
    nonisolated func agentCall(_ tool: String, _ arguments: JSONValue) async -> (text: String, failed: Bool) {
        let hosts = await agentHostSnapshot()
        let listing = hosts.isEmpty ? "No host is connected in Soltz. The user opens a tab on a host first."
            : hosts.map { "\($0.name)\t\($0.address)" }.joined(separator: "\n")
        switch tool {
        case "list_hosts":
            return (listing, false)
        case "run_command":
            guard let host = arguments["host"]?.string, let command = arguments["command"]?.string, !command.isEmpty else {
                return ("run_command takes a host and a command.", true)
            }
            let named = hosts.first { [$0.name, $0.address].contains { $0.caseInsensitiveCompare(host) == .orderedSame } }
            guard let via = named?.session else {
                return ("“\(host)” is not connected in Soltz. Connected now:\n\(listing)", true)
            }
            var limit: UInt32 = 60
            if case .int(let seconds) = arguments["timeout_seconds"] { limit = UInt32(min(max(seconds, 1), 600)) }
            do {
                let ran = try await via.run(command: command, timeoutSecs: limit)
                var text = ran.stdout
                if ran.truncated { text += "\n[the rest of its output is left out]" }
                if !ran.stderr.isEmpty { text += "\n[stderr]\n\(ran.stderr)" }
                text += ran.timedOut ? "\n[not ended after \(limit) s, and no longer waited for]"
                    : "\n[exit \(ran.code.map(String.init) ?? "unknown")]"
                return (text, ran.code != 0)
            } catch {
                return (describe(error), true)
            }
        default:
            return ("No tool is called \(tool).", true)
        }
    }
}
