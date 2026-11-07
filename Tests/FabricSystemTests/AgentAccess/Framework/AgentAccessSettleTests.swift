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
        try await ProcessRig.with { rig in
            // Arrange
            let approved = try await ApprovedAccessClient.start(on: rig, scope: "read", catalog: .withFixtures)
            let before = try await approved.client.listTools()

            // Act
            try await rig.settle()
            let numbers = try await approved.client.callTool("fixture_numbers", arguments: ["from": 1, "count": 2])
            try await rig.settle()
            let after = try await approved.client.listTools()
            try await approved.stop()

            // Assert
            #expect(after == before)
            #expect(try numbers.member("structured").member("numbers").elements().map { try $0.decode(Int64.self, at: "value") } == [1, 2])
        }
    }
}
