import FabricCore
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import Foundation

/// A third-party MCP client approved on alice's account by the app's own writer (agent access 4.4, 17.3): an agent
/// host serving the production composition (`--agent-access on`, on a port the system picks), alice signed in through
/// it, and the SDK connected through the shipped relay. The client's first call records its request and is refused;
/// the agent host quits, an app host on the same root approves it through its `approveAgentClient` line (the app's
/// `AccessGrantWriter`, as the approval sheet does; only the app writes grants) and quits, and the agent host is
/// launched again, so the server the scenario calls reads the written grants at its start and no wait on the change of
/// access is needed. (A rig settle never returns while an agent-access host
/// listens, because the loopback listener's accept loop counts as busy, so the scenario does not settle.)
struct ApprovedAccessClient: Sendable {
    /// The client identity the relay reports.
    static let identity = "claude-test"

    /// The agent host's options for `catalog`.
    private static func arguments(_ catalog: ServedCatalog) -> [String] {
        ["--agent-access", catalog.option, "--access-port", "any", "--presenter-authorization", "authorized"]
    }

    /// The agent host that serves the approved client.
    let agent: ProcessRigHost
    /// Alice's account.
    let account: SystemAccount
    /// The SDK-driven client.
    let client: MCPClientPeer

    /// Turns agent access on as Settings writes it, launches the agent host serving `catalog`, signs alice in through
    /// it, has the client's first call record its request, approves it at `scope` (`read` or `readAndSend`) from an app
    /// host, relaunches the agent host and connects the client again: three hosts, the rig's most.
    static func start(on rig: ProcessRig, scope: String, catalog: ServedCatalog = .production) async throws -> ApprovedAccessClient {
        let preferences = try await DevicePreferences.open(FabricPaths(root: rig.root), profile: .host, signals: SilentSignals())
        try await preferences.setAgentAccess(.on)
        let first = try await rig.launch(.agent, arguments: arguments(catalog))
        let firstPort = try await AccessServerStart.of(first).port
        let account = try await rig.signIn("alice", through: first)
        let requester = try await MCPClientPeer.start()
        try await requester.connect(.relay(host: try HostBinary.built.url(), port: firstPort, identity: identity), era: .modern)
        let refused = ToolCallAnswer(try await requester.callTool("get_operation", arguments: ["operation": "op_AAAAAAAAAAAAAAAAAAAAAA"]))
        try await requester.disconnect()
        await requester.stop()
        guard refused == ToolCallAnswer(isError: true, leadingCode: "client_not_approved") else {
            throw ApprovedAccessFailure.firstCallNotRefused(refused.leadingCode)
        }
        try await first.quit()
        let app = try await rig.launch(.app)
        _ = try await app.command("approveAgentClient", ["client": .string(identity), "scope": .string(scope)])
        try await app.quit()
        let agent = try await rig.launch(.agent, arguments: arguments(catalog))
        let port = try await AccessServerStart.of(agent).port
        let client = try await MCPClientPeer.start()
        try await client.connect(.relay(host: try HostBinary.built.url(), port: port, identity: identity), era: .modern)
        return ApprovedAccessClient(agent: agent, account: account, client: client)
    }

    /// Writes this Mac's background-delivery preference into the rig's `registry.sqlite` as the app's Settings pane
    /// does (the rig's three hosts are all in use by then, so no app host can be launched to write it).
    static func writeBackgroundDelivery(_ preference: BackgroundDeliveryPreference, on rig: ProcessRig) async throws {
        let preferences = try await DevicePreferences.open(FabricPaths(root: rig.root), profile: .host, signals: SilentSignals())
        try await preferences.setBackgroundDelivery(preference)
    }

    /// Disconnects and stops the client.
    func stop() async throws {
        try await client.disconnect()
        await client.stop()
    }
}

/// A tool call's result as the SDK returned it, read the way an agent reads it (agent access 10.1): the error flag and
/// the code that leads the text mirror.
struct ToolCallAnswer: Sendable, Equatable {
    /// Whether the result is `isError`.
    let isError: Bool
    /// The first word of the first text block (an error's code).
    let leadingCode: String

    /// The answer a test expects.
    init(isError: Bool, leadingCode: String) {
        self.isError = isError
        self.leadingCode = leadingCode
    }

    /// The answer of the SDK's `call_tool` result.
    init(_ result: JSONView) {
        isError = (try? result.decode(Bool.self, at: "is_error")) == true
        let text = (try? result.member("content").elements().first?.decode(String.self, at: "text")) ?? ""
        leadingCode = String(text.prefix { $0.isLetter || $0 == "_" })
    }
}

/// The catalog the agent host serves (agent access 7, 17.3): production's (`--agent-access on`) or production's followed
/// by the fixtures' (`--agent-access fixtures`).
enum ServedCatalog: Sendable {
    /// The catalog that ships.
    case production
    /// Production's tools, then `FabricAgentAccessFixtures`'.
    case withFixtures

    /// The `--agent-access` value.
    var option: String {
        switch self {
        case .production: "on"
        case .withFixtures: "fixtures"
        }
    }
}

/// Why an approved client could not be set up.
enum ApprovedAccessFailure: Error, Equatable {
    /// The client's first call was not refused as unapproved; its code.
    case firstCallNotRefused(String)
}

/// Signals nobody hears: the scenario writes the preference as the app would, before any host listens.
private final class SilentSignals: ProcessSignals {
    /// Posts nothing.
    func post(_ signal: FabricStore.ProcessSignal) {}

    /// Nothing arrives.
    func incoming() -> TrackedStream<FabricStore.ProcessSignal> {
        let pair = TrackedStream.makeStream(of: FabricStore.ProcessSignal.self)
        pair.continuation.finish()
        return pair.stream
    }
}
