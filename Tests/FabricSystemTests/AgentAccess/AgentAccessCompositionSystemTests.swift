import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The production composition served by an agent-role `FabricHost --clock manual --agent-access on` and reached through
/// the shipped relay by the MCP SDK (agent access 2.6, 2.7, 4.3, 4.4, 17.3; capability test of W12.7e): the production
/// catalog is listed before approval, an unapproved call answers `client_not_approved`, records its request and posts
/// `fab1.a.request` through the host's recording presenter with background delivery off (the notices follow the agent
/// access preference, not delivery), and the catalog summary the agent published at start in `access_catalog` names
/// exactly the tools it serves. The host binds a port the system picks (`--access-port any`), so no other process can
/// take it first, and a server that fails to start ends the wait with its reason.
@Suite(.scratchDirectory, .serialized)
struct AgentAccessCompositionSystemTests {
    /// Agent access turned on and background delivery turned off, as the app's Settings writes them, before the agent
    /// starts.
    private static func turnOnWithDeliveryOff(_ root: URL) async throws {
        let preferences = try await DevicePreferences.open(FabricPaths(root: root), profile: .host, signals: QuietSignals())
        try await preferences.setAgentAccess(.on)
        try await preferences.setBackgroundDelivery(.off)
    }

    @Test func agentHostServesTheProductionCatalogAndRecordsUnapprovedRequests() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            try await Self.turnOnWithDeliveryOff(rig.root)
            let agent = try await rig.launch(
                .agent, arguments: ["--agent-access", "on", "--access-port", "any", "--presenter-authorization", "authorized"])
            let port = try await AccessServerStart.of(agent).port
            let client = try await MCPClientPeer.start()

            // Act
            try await client.connect(.relay(host: try HostBinary.built.url(), port: port, identity: "claude-test"), era: .modern)
            let tools = try await client.listTools()
            let refused = try await client.callTool("get_operation", arguments: ["operation": "op_unknown"])
            try await client.disconnect()
            await client.stop()
            let delivered = try SharedNotificationCenter(file: rig.center).listing().delivered.map(\.identifier.rawValue)
            let summary = try await AgentStatusStore.open(FabricPaths(root: rig.root), profile: .host).catalogSummary()

            // Assert
            #expect(tools == (try AccessCatalog.production().descriptors.map(\.name.rawValue)))
            #expect((try? refused.decode(Bool.self, at: "is_error")) == true)
            let text = (try? refused.member("content").elements().first?.decode(String.self, at: "text")) ?? ""
            #expect(text.hasPrefix("client_not_approved"))
            #expect(delivered.contains { $0.hasPrefix("fab1.a.request.") })
            guard case .published(let published) = summary else {
                Issue.record("no catalog summary was published")
                return
            }
            #expect(published.tools.map(\.name) == tools)
        }
    }
}

/// Signals nobody hears: the test writes the preference as the app would, before any host listens.
private final class QuietSignals: ProcessSignals {
    /// Posts nothing.
    func post(_ signal: FabricStore.ProcessSignal) {}

    /// Nothing arrives.
    func incoming() -> TrackedStream<FabricStore.ProcessSignal> {
        let pair = TrackedStream.makeStream(of: FabricStore.ProcessSignal.self)
        pair.continuation.finish()
        return pair.stream
    }
}
