import FabricJSON
import FabricTestHarness
import Foundation

/// One client app of agent access in a capability test (agent access 17.2, 3.10): the official MCP Python SDK, which
/// Fabric did not write, started as its stdio server on the shipped relay pump (`FabricHost --mcp-relay`, the bridge's
/// pump over a loopback upstream in place of XPC), which reaches the agent's listener. The client is measured as the
/// signed test program `identity`, as the relay's preamble says; everything from the measurement on is the agent's
/// production code.
///
/// A call answers when the agent answered it: nothing moves the Mac's clock while a call runs, so a test calls a
/// command tool with `wait_seconds: 0`, settles the app and the agent, and reads the operation with `get_operation`.
final class CapabilityMCPClient: Sendable {
    /// The SDK's peer process.
    let peer: MCPClientPeer
    /// The client app's identity.
    let identity: String

    /// A client of `agent` as `identity`, connected in the 2026-07-28 era; with `channel`, the live-events entry's
    /// connection (`--claude-channel`), which speaks the 2025-11-25 era only (agent access 8.7).
    static func connect(to agent: CapabilityAgent, as identity: String, channel: Bool = false) async throws -> CapabilityMCPClient {
        let peer = try await MCPClientPeer.start()
        do {
            try await peer.connect(
                .relay(host: try FabricHostExecutable.url(), port: agent.port, identity: identity, channel: channel), era: channel ? .legacy : .modern,
                readTimeout: requestPatience)
        } catch {
            await peer.stop()
            throw error
        }
        return CapabilityMCPClient(peer: peer, identity: identity)
    }

    /// How long the SDK waits for any one answer: longer than the runner's own hang watch (no test ended for 300 s), so on
    /// a loaded Mac a slow answer is waited for and a real hang is the watch's, with its pending waits, never the SDK's
    /// 60 s default read timeout, which failed a correct run (N28L-14: AgentAccessCapabilityTests' wait for events in a
    /// whole run of 1,214 s). Nothing in a test waits on this: every answer a test reads, the agent gave once settled.
    static let requestPatience = Duration.seconds(900)

    /// A client over `peer`.
    private init(peer: MCPClientPeer, identity: String) {
        self.peer = peer
        self.identity = identity
    }

    /// Calls `tool` with `arguments` and returns the result as the SDK read it.
    func call(_ tool: String, _ arguments: JSONObject = [:]) async throws -> ToolResult {
        ToolResult(try await peer.callTool(tool, arguments: arguments))
    }

    /// Starts calling `tool` with `arguments` and returns once the client wrote the request, without its answer: a
    /// call made afterwards reaches the agent after it, so once that call answered, the agent has read this one and
    /// a settle brings it to its next wait. `finish(_:)` reads its answer once the agent gave it.
    func start(_ tool: String, _ arguments: JSONObject = [:]) async throws -> StartedCall {
        let call = StartedCall(handle: "\(tool)-\(UUID().uuidString)")
        try await peer.beginCall(tool, arguments: arguments, handle: call.handle)
        return call
    }

    /// The answer of `call` as the SDK read it, once the agent gave it: a test reads it after settling until the agent
    /// answered, so nothing waits on the clock.
    func finish(_ call: StartedCall) async throws -> ToolResult {
        ToolResult(try await peer.awaitCall(call.handle))
    }

    /// Disconnects and stops the SDK; a second stop does nothing.
    func stop() async {
        try? await peer.disconnect()
        await peer.stop()
    }
}

/// A tool call a client started and has not read the answer of (`CapabilityMCPClient.start(_:_:)`).
struct StartedCall: Sendable {
    /// The peer's name for the call.
    let handle: String
}

/// One `tools/call` result as the SDK read it (agent access 10.1, 5.10).
struct ToolResult: Sendable {
    /// Whether the result is `isError`.
    let isError: Bool
    /// The structured content, `nil` for an error.
    let structured: JSONView?
    /// The first text block.
    let text: String
    /// The error object of `_meta` (`app.fabric/error`), `nil` for a success.
    let error: JSONView?

    /// The result of the SDK's `call_tool` answer.
    init(_ result: JSONView) {
        isError = (try? result.decode(Bool.self, at: "is_error")) == true
        structured = try? result.member("structured")
        text = (try? result.member("content").elements().first?.decode(String.self, at: "text")) ?? ""
        error = try? result.member("meta").member("app.fabric/error")
    }

    /// The error's code, `nil` for a success.
    var errorCode: String? {
        try? error?.decode(String.self, at: "code")
    }

    /// The structured content, which a success has; a refusal fails the test with its text.
    var content: JSONView {
        get throws {
            guard !isError, let structured else {
                throw CapabilityFailure.refused(text)
            }
            return structured
        }
    }
}

/// The `FabricHost` executable whose `--mcp-relay` mode the SDK starts: `FABRIC_HOST_BIN` (set by `scripts/test.sh`),
/// else the one the build put beside the test bundle.
enum FabricHostExecutable {
    /// The executable's URL.
    static func url() throws -> URL {
        if let path = ProcessInfo.processInfo.environment["FABRIC_HOST_BIN"] {
            return URL(filePath: path, directoryHint: .notDirectory)
        }
        let candidate = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "FabricHost", directoryHint: .notDirectory)
        guard FileManager.default.isExecutableFile(atPath: candidate.path(percentEncoded: false)) else {
            throw CapabilityFailure.missingHost(candidate.path(percentEncoded: false))
        }
        return candidate
    }

    /// A class of this target, so `Bundle(for:)` names the test bundle.
    private final class Marker {}
}
