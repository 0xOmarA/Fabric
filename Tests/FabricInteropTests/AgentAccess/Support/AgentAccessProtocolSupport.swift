import FabricJSON
import FabricTestHarness
import Foundation

/// An agent-role `FabricHost` serving agent access with the fixture catalog and no account (agent access 17.1's
/// protocol interop layer): `--host-role=agent --clock manual --agent-access fixtures --access-port any` on a fresh
/// root, so every listing, answer and refusal a client meets comes from the production composition through the shipped
/// relay. With no account no client can be approved (a grant is per client and account, 4.2), so these tests reach only
/// what needs no approval. Its clock is manual and nothing moves it, so its rate buckets never refill on their own
/// (TESTING rule 2). It exits when its stdin closes, which is the harness's lifeline.
struct FixtureAccessHost: Sendable {
    /// The host process.
    let peer: JSONLinePeer
    /// The loopback port the access server bound.
    let port: UInt16
    /// The host executable, which the clients also start as the relay.
    let executable: URL

    /// Why the host serves no agent access.
    struct NotListening: Error {
        /// The reason the host wrote with `accessFailed`, or what the listening event lacked.
        let reason: String
    }

    /// Starts a host on a fresh root and waits until its access server listens; a server that fails to start ends the
    /// wait with the host's reason.
    static func start() async throws -> FixtureAccessHost {
        let executable = try FabricHostBinary.url()
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "agent-access-interop")
        let root = directory.appending(path: "root", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "agent-access-host", executable: executable,
                arguments: [
                    "--host-role=agent", "--root", root.path(percentEncoded: false), "--clock", "manual", "--agent-access", "fixtures",
                    "--access-port", "any",
                ],
                environment: ["TMPDIR": directory.path(percentEncoded: false)],
                logFile: directory.appending(path: "agent-access-host.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        let peer = JSONLinePeer(process: process)
        do {
            let port = try await listeningPort(of: peer)
            return FixtureAccessHost(peer: peer, port: port, executable: executable)
        } catch {
            await peer.stop()
            throw error
        }
    }

    /// The port of the first of `accessListening` and `accessFailed` the host writes; the other wait is cancelled.
    private static func listeningPort(of peer: JSONLinePeer) async throws -> UInt16 {
        try await withThrowingTaskGroup(of: UInt16.self) { group in
            group.addTask {
                let event = try await peer.waitForEvent(named: "accessListening")
                guard let port = UInt16(exactly: try event.data.decode(Int64.self, at: "port")) else {
                    throw NotListening(reason: "accessListening named no TCP port")
                }
                return port
            }
            group.addTask {
                let event = try await peer.waitForEvent(named: "accessFailed")
                throw NotListening(reason: (try? event.data.decode(String.self, at: "reason")) ?? "")
            }
            guard let port = try await group.next() else {
                throw NotListening(reason: "neither event arrived")
            }
            group.cancelAll()
            return port
        }
    }

    /// The host's pid, for pausing it.
    var processIdentifier: Int32 {
        peer.process.processIdentifier
    }

    /// The relay command a client starts: `FabricHost --mcp-relay --port <port> --client-identity <identity>`, with
    /// `--claude-channel` for a channel connection (agent access 3.10, 8.7).
    func relay(_ identity: String, channel: Bool = false) -> RawServer {
        RawServer(
            executable: executable,
            arguments: ["--mcp-relay", "--port", String(port), "--client-identity", identity] + (channel ? ["--claude-channel"] : []))
    }

    /// The SDK's stdio command for the relay.
    func sdkRelay(_ identity: String) -> MCPServerCommand {
        .relay(host: executable, port: port, identity: identity)
    }

    /// Stops the host.
    func stop() async {
        await peer.stop()
    }
}

/// A stdio server the MCP peer starts itself for `raw` (agent access 17.2).
struct RawServer: Sendable {
    /// The executable.
    let executable: URL
    /// Its arguments.
    let arguments: [String]
}

/// One line a test writes raw, without its newline.
enum RawLine: Sendable {
    /// UTF-8 text.
    case text(String)
    /// Bytes as given, which need not be UTF-8.
    case bytes([UInt8])
    /// This many bytes of `x`: a line over a bound.
    case filler(Int)

    /// The peer's arguments for the line.
    fileprivate var arguments: JSONObject {
        switch self {
        case .text(let text): ["text": .string(text)]
        case .bytes(let bytes): ["base64": .string(Data(bytes).base64EncodedString())]
        case .filler(let count): ["filler": .number(JSONNumber(count))]
        }
    }
}

/// What one raw line drew: the answers asked for and the server notifications read on the way.
struct RawRead: Sendable {
    /// Responses, in arrival order.
    let answers: [JSONView]
    /// Messages with a method (notifications, server requests).
    let notifications: [JSONView]

    /// The one answer the line drew, or a failure naming how many came.
    var answer: JSONView {
        get throws {
            guard answers.count == 1, let answer = answers.first else {
                throw RawWireFailure.answers(expected: 1, got: answers.count)
            }
            return answer
        }
    }
}

/// How a raw connection ended: what stdout held after the last line, stderr and the exit status.
struct RawEnding: Sendable {
    /// Responses left on stdout.
    let answers: [JSONView]
    /// Messages with a method left on stdout.
    let notifications: [JSONView]
    /// Everything the server wrote to stderr.
    let stderr: String
    /// Its exit status.
    let status: Int64
}

/// Why a raw step read something other than what the test asked for.
enum RawWireFailure: Error, Equatable {
    /// A line drew a different number of answers.
    case answers(expected: Int, got: Int)
}

/// The peer's schema report (agent access 17.2): messages checked, violations, `"id": null` lines, and per answered
/// method the answers whose server info carried an icon.
struct InteropSchemaReport: Sendable, Equatable {
    /// Messages checked.
    let checked: Int
    /// What failed, by message.
    let violations: [String]
    /// Lines whose `id` member was JSON null.
    let nullIDs: Int
    /// Per method, the answers whose server info carried an icon.
    let icons: [String: Int]
}

extension MCPClientPeer {
    /// Starts `server` for raw lines (agent access 17.2's `raw`): the peer launches it itself, with the SDK's default
    /// environment, and validates every line it writes.
    func rawStart(_ server: RawServer) async throws {
        _ = try await peer.send(
            "raw",
            [
                "action": "start", "command": .string(server.executable.path(percentEncoded: false)),
                "args": .array(server.arguments.map { .string($0) }),
            ])
    }

    /// Writes `line` raw and reads exactly `answers` answers (none for a line nothing answers).
    func rawLine(_ line: RawLine, answers: Int) async throws -> RawRead {
        var arguments = line.arguments
        arguments["action"] = "line"
        arguments["answers"] = .number(JSONNumber(answers))
        let read = try await peer.send("raw", .object(arguments))
        return RawRead(answers: try read.member("answers").elements(), notifications: try read.member("notifications").elements())
    }

    /// Closes the raw server's stdin and reads it to its end.
    func rawEnd() async throws -> RawEnding {
        let ending = try await peer.send("raw", ["action": "end"])
        return RawEnding(
            answers: try ending.member("answers").elements(), notifications: try ending.member("notifications").elements(),
            stderr: try ending.decode(String.self, at: "stderr"), status: try ending.decode(Int64.self, at: "status"))
    }

    /// The schema validation so far, with the null-id and icon counts.
    var schemaReport: InteropSchemaReport {
        get async throws {
            let report = try await peer.send("schema_report")
            var icons: [String: Int] = [:]
            for member in try report.member("icons").members() {
                icons[member.key.rawValue] = try member.value.decode(Int.self)
            }
            return InteropSchemaReport(
                checked: try report.decode(Int.self, at: "checked"),
                violations: try report.member("violations").elements().map { (try? $0.decode(String.self, at: "message")) ?? "?" },
                nullIDs: try report.decode(Int.self, at: "null_ids"), icons: icons)
        }
    }
}

/// A raw connection of one MCP peer to one server (agent access 17.2): lines in, answers read in lockstep.
struct RawWire: Sendable {
    /// The peer driving it.
    let client: MCPClientPeer

    /// Starts `server` on `client`.
    static func open(_ client: MCPClientPeer, _ server: RawServer) async throws -> RawWire {
        try await client.rawStart(server)
        return RawWire(client: client)
    }

    /// Writes `text` and reads its one answer.
    func answer(_ text: String) async throws -> JSONView {
        try await client.rawLine(.text(text), answers: 1).answer
    }

    /// Writes `line` and reads its one answer.
    func answer(_ line: RawLine) async throws -> JSONView {
        try await client.rawLine(line, answers: 1).answer
    }

    /// Writes `line`, which nothing answers.
    func unanswered(_ line: RawLine) async throws -> RawRead {
        try await client.rawLine(line, answers: 0)
    }

    /// Closes the server's stdin and reads it to its end.
    func end() async throws -> RawEnding {
        try await client.rawEnd()
    }
}

/// Raw JSON-RPC lines (agent access 3.6): modern requests carry the per-request `_meta`, legacy ones none.
enum RPCLines {
    /// The per-request `_meta` of a 2026-07-28 request naming `version`.
    static func meta(version: String = "2026-07-28", capabilities: Bool = true) -> String {
        let declared = capabilities ? #","io.modelcontextprotocol/clientCapabilities":{}"# : ""
        return #"{"io.modelcontextprotocol/protocolVersion":"\#(version)""#
            + declared + #","io.modelcontextprotocol/clientInfo":{"name":"raw-interop","version":"1"}}"#
    }

    /// A modern request: `params` are its members without braces, `_meta` added.
    static func modern(_ id: Int, _ method: String, _ params: String = "", version: String = "2026-07-28", capabilities: Bool = true) -> String {
        let members = params.isEmpty ? "" : params + ","
        let requestMeta = meta(version: version, capabilities: capabilities)
        return #"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":{\#(members)"_meta":\#(requestMeta)}}"#
    }

    /// A legacy request: `params` are its members without braces.
    static func legacy(_ id: Int, _ method: String, _ params: String = "") -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":{\#(params)}}"#
    }

    /// `initialize` asking for `version`.
    static func initialize(_ id: Int, version: String) -> String {
        legacy(id, "initialize", #""protocolVersion":"\#(version)","capabilities":{},"clientInfo":{"name":"raw-interop","version":"1"}"#)
    }

    /// A notification.
    static func notification(_ method: String) -> String {
        #"{"jsonrpc":"2.0","method":"\#(method)"}"#
    }
}

/// What a test reads off one answer.
enum RPCAnswer {
    /// The answer's id when it has one that is an integer.
    static func id(_ answer: JSONView) -> Int64? {
        try? answer["id"]?.int64()
    }

    /// Whether the answer has an `id` member at all.
    static func hasID(_ answer: JSONView) -> Bool {
        answer["id"] != nil
    }

    /// The error code, `nil` for a result.
    static func code(_ answer: JSONView) -> Int64? {
        try? answer["error"]?.decode(Int64.self, at: "code")
    }

    /// The answer as text, for searching members and for messages.
    static func text(_ view: JSONView) -> String {
        (try? String(decoding: view.value().encoded(), as: UTF8.self)) ?? "?"
    }
}

/// One answer as a test compares it: what it answered, its id (absent: no `id` member) and its error code (absent: a
/// result).
struct Answered: Sendable, Equatable, CustomStringConvertible {
    /// What the line was.
    let label: String
    /// The answer's id.
    let id: Int64?
    /// Its error code.
    let code: Int64?

    /// An answer as read.
    init(_ label: String, _ answer: JSONView) {
        self.label = label
        id = RPCAnswer.id(answer)
        code = RPCAnswer.code(answer)
    }

    /// An expected answer.
    init(_ label: String, id: Int64?, code: Int64?) {
        self.label = label
        self.id = id
        self.code = code
    }

    /// `label: id → code`.
    var description: String {
        "\(label): \(id.map(String.init) ?? "no id") → \(code.map(String.init) ?? "result")"
    }
}
