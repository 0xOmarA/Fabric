import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// The kit's worlds settle while agent access serves (agent access 17.3; backbone 3.7): the agent host's loopback
/// listener waits for the next client, and each connection for the client's next frame, at tracked waits, so a rig
/// settles while an agent-access host listens with a client connected and idle, and the client's session still answers
/// afterwards. Before, the accept loop counted as busy and a settle never returned.
@Suite(.scratchDirectory, .serialized)
struct AgentAccessSettleTests {
    /// A rig settles twice, before and after a connected client's call, and the client lists the same tools after the
    /// settles as before them.
    @Test func rigSettlesWhileAClientIsConnectedToAnAgentAccessHost() async throws {
        try await MCPScenario.with { kit in
            let client = try await kit.client(.read)
            let before = try await client.listTools()

            try await kit.settle()
            let listing = try await client.callTool("list_accounts", arguments: [:])
            try await kit.settle()
            let after = try await client.listTools()
            try await client.disconnect()
            await client.stop()

            #expect(after == before)
            #expect(try listing.member("structured").member("accounts").elements().count == 1)
        }
    }
}
