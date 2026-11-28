package import FabricJSON
package import Foundation

/// One MCP client app played by the official MCP Python SDK (agent access 17.2, 17.3): a typed wrapper over the
/// JSON-lines peer `Tests/Peers/mcp/mcp_peer.py`, as `NioPeer` is over nio. Every message the server writes is
/// validated against the official schema of the negotiated revision; `schemaOracle` reads the outcome.
///
/// ```swift
/// let client = try await MCPClientPeer.start()
/// try await client.connect(MCPServerCommand.relay(host: host, port: port, identity: "sdk"), era: .modern)
/// let result = try await client.callTool("echo", ["payload": "hi"])
/// ```
package struct MCPClientPeer: Sendable {
    /// The peer process.
    package let peer: JSONLinePeer

    /// Starts a peer that validates against the pinned schemas in `.tools/mcp-spec`.
    package static func start() async throws(HarnessFailure) -> MCPClientPeer {
        let environment = HarnessEnvironment.current
        let schemas = environment.toolsDirectory.appending(path: "mcp-spec", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: schemas.appending(path: "2026-07-28/schema.json").path(percentEncoded: false)) else {
            throw .toolMissing(name: "mcp-spec", path: schemas.path(percentEncoded: false))
        }
        let logs = try await HarnessPool.shared.allocateDirectory(suite: "mcp-peer-logs")
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let peer = try await PythonPeer.launch(
            name: "mcp-peer", script: "mcp/mcp_peer.py",
            arguments: ["--schema-dir", schemas.path(percentEncoded: false), "--log-dir", logs.path(percentEncoded: false)])
        return MCPClientPeer(peer: peer)
    }

    /// Connects through `server` in `era`; `pausing` is a process the peer stops before connecting and continues the
    /// moment the SDK writes its fallback `initialize` (a paused host, as an agent behind launchd's throttle is).
    ///
    /// `declaring` is what the client declares beyond the era (agent access 17.3's client profiles): its
    /// `clientInfo` and its elicitation; nothing beyond the SDK's defaults when `nil`.
    @discardableResult
    package func connect(
        _ server: MCPServerCommand, era: MCPClientEra, pausing: Int32? = nil, declaring: MCPClientDeclaration? = nil,
        readTimeout: Duration? = nil
    ) async throws(HarnessFailure) -> String {
        var arguments: JSONObject = [
            "command": .string(server.executable.path(percentEncoded: false)), "args": .array(server.arguments.map { .string($0) }),
            "era": .string(era.rawValue), "label": .string(server.label),
        ]
        if let readTimeout {
            arguments["read_timeout_seconds"] = .number(JSONNumber(Int(readTimeout.components.seconds)))
        }
        if let pausing {
            arguments["pause_pid"] = .string(String(pausing))
        }
        if let declaring {
            arguments["client_info"] = ["name": .string(declaring.name), "version": .string(declaring.version)]
            arguments["elicitation"] = .string(declaring.elicitation.rawValue)
        }
        let result = try await peer.send("connect", .object(arguments))
        return (try? result.decode(String.self, at: "protocol_version")) ?? ""
    }

    /// The listed tool names.
    package func listTools() async throws(HarnessFailure) -> [String] {
        let result = try await peer.send("list_tools")
        return (try? result.decode([String].self, at: "tools")) ?? []
    }

    /// Every page of `tools/list` as the SDK read it (agent access AA-G1): `tools` (the names), `pages`, `listed` (each
    /// `Tool` object as the SDK parsed it), `invalid_names` (the names the SDK's `validate_tool_name` refuses) and `raw`
    /// (each page's response line exactly as the server wrote it, for byte identity across connections).
    package func listing() async throws(HarnessFailure) -> JSONView {
        try await peer.send("list_tools")
    }

    /// One page of `tools/list` from `cursor` (`nil`: the first page), as the SDK read it: the page's tool names and its
    /// `nextCursor` (agent access 7.1, AA-I4).
    package func toolsPage(cursor: String?) async throws(HarnessFailure) -> MCPToolsPage {
        var arguments: JSONObject = [:]
        if let cursor {
            arguments["cursor"] = .string(cursor)
        }
        let page = try await peer.send("list_tools_page", .object(arguments))
        return MCPToolsPage(tools: (try? page.decode([String].self, at: "tools")) ?? [], nextCursor: try? page.decode(String.self, at: "next_cursor"))
    }

    /// Calls a tool with a payload of `payloadBytes` characters.
    package func callTool(_ name: String, payloadBytes: Int) async throws(HarnessFailure) -> JSONView {
        try await peer.send("call_tool", ["name": .string(name), "payload_bytes": .number(JSONNumber(payloadBytes))])
    }

    /// Calls a tool with the JSON object `arguments`; answers `is_error`, `structured` and `content` as the SDK read them.
    package func callTool(_ name: String, arguments: JSONObject) async throws(HarnessFailure) -> JSONView {
        try await peer.send("call_tool", ["name": .string(name), "arguments": .object(arguments)])
    }

    /// Starts calling a tool with `arguments` under `handle` and returns once the SDK has written the request, leaving
    /// the call to answer later: a request the peer writes afterwards reaches the server after this one, so a later
    /// call's answer shows that the server read it. `awaitCall(_:)` reads its answer.
    package func beginCall(_ name: String, arguments: JSONObject, handle: String) async throws(HarnessFailure) {
        _ = try await peer.send("begin_call", ["handle": .string(handle), "name": .string(name), "arguments": .object(arguments)])
    }

    /// The answer of the call `beginCall` started under `handle`, as `callTool` answers it, once the server answered.
    package func awaitCall(_ handle: String) async throws(HarnessFailure) -> JSONView {
        try await peer.send("await_call", ["handle": .string(handle)])
    }

    /// Reads a resource; blobs come back as their size, SHA-256, MIME type and `_meta`.
    package func readResource(_ uri: String) async throws(HarnessFailure) -> JSONView {
        try await peer.send("read_resource", ["uri": .string(uri)])
    }

    /// Reads a resource as `readResource` does, and answers a JSON-RPC error as `{"error": {code, message, data}}`
    /// instead of failing, so a test reads the error's code and Fabric's error object.
    package func readResourceAnswer(_ uri: String) async throws(HarnessFailure) -> JSONView {
        try await peer.send("read_resource", ["uri": .string(uri), "report_errors": true])
    }

    /// Disconnects; the SDK stops the server process.
    package func disconnect() async throws(HarnessFailure) {
        _ = try await peer.send("disconnect")
    }

    /// The schema validation so far.
    package var schemaOracle: MCPSchemaOracle {
        get async throws(HarnessFailure) {
            let report = try await peer.send("schema_report")
            return MCPSchemaOracle(
                checked: (try? report.decode(Int.self, at: "checked")) ?? 0,
                violations: ((try? report.member("violations").elements()) ?? []).map { view in
                    (try? view.decode(String.self, at: "message")) ?? "?"
                })
        }
    }

    /// Stops the peer.
    package func stop() async {
        await peer.stop()
    }
}

/// One page of `tools/list` as a client read it.
package struct MCPToolsPage: Sendable, Hashable {
    /// The page's tool names, in listing order.
    package let tools: [String]
    /// The cursor of the next page, `nil` on the last.
    package let nextCursor: String?

    /// A page.
    package init(tools: [String], nextCursor: String?) {
        self.tools = tools
        self.nextCursor = nextCursor
    }
}

/// What the peer's schema validation found (agent access 17.2): every server message checked against its revision's
/// official `schema.json`.
package struct MCPSchemaOracle: Sendable, Hashable {
    /// Messages checked.
    package let checked: Int
    /// What failed, by message.
    package let violations: [String]
}

/// What a client declares when it connects, beyond its era (agent access 0.2, 17.3): its `clientInfo` and its
/// elicitation.
package struct MCPClientDeclaration: Sendable, Hashable {
    /// `clientInfo.name`.
    package let name: String
    /// `clientInfo.version`.
    package let version: String
    /// The elicitation it declares and how it answers.
    package let elicitation: MCPElicitation

    /// A declaration.
    package init(name: String, version: String, elicitation: MCPElicitation) {
        self.name = name
        self.version = version
        self.elicitation = elicitation
    }
}

/// The elicitation a client declares (the SDK declares form and URL together) and how it answers a request.
package enum MCPElicitation: String, Sendable, Hashable {
    /// No elicitation capability.
    case none
    /// Declared; every request declined at once.
    case declined
    /// Declared; no request ever answered, until the session closes.
    case silent
}

/// The era a peer connects in.
package enum MCPClientEra: String, Sendable, CaseIterable {
    /// `auto`: the SDK probes `server/discover` and falls back to `initialize`.
    case auto
    /// 2026-07-28 adopted directly.
    case modern = "2026-07-28"
    /// The handshake at 2025-11-25.
    case legacy
    /// The handshake at 2025-06-18.
    case legacyJune = "2025-06-18"
}

/// The stdio server a peer starts.
package struct MCPServerCommand: Sendable {
    /// The executable.
    package let executable: URL
    /// Its arguments.
    package let arguments: [String]
    /// A label for its stderr log.
    package let label: String

    /// `FabricHost --mcp-relay --port <port> --client-identity <identity>` (agent access 3.10), with `--claude-channel`
    /// when `channel`: the live-events entry's connection (8.7).
    package static func relay(host: URL, port: UInt16, identity: String, channel: Bool = false) -> MCPServerCommand {
        MCPServerCommand(
            executable: host,
            arguments: ["--mcp-relay", "--port", String(port), "--client-identity", identity] + (channel ? ["--claude-channel"] : []),
            label: identity.replacingOccurrences(of: "/", with: "_"))
    }

    /// The bundled bridge `Contents/Helpers/fabric-mcp` of an assembled `Fabric.app`, with no argument, as a client
    /// app's MCP configuration starts it (agent access 3.2): it reaches the shipped agent's Mach service, the `gui`
    /// suite's AA-GUI1.
    package static func bundledBridge(_ helper: URL, label: String) -> MCPServerCommand {
        MCPServerCommand(executable: helper, arguments: [], label: label)
    }
}
