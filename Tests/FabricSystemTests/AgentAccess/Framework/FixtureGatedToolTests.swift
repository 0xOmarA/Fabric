import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_gated` (agent access 7.9): its one account gate case, `.action(.searchUsers)`, holds for alice's full
/// account, so a read-only client lists the tool and its call answers the gate.
@Suite(.scratchDirectory, .serialized)
struct FixtureGatedToolTests {
    /// The tool is listed for alice and `gate: action` answers `action`.
    @Test func actionGateHoldsForAFullAccount() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.read)

            // Act
            let listed = try await client.listTools()
            let answer = try await client.callTool("fixture_gated", arguments: ["gate": "action"])
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(listed.contains("fixture_gated"))
            #expect(try answer.member("structured").decode(String.self, at: "gate") == "action")
        }
    }
}

/// What the generic tests need to call `fixture_gated` (agent access 17.4): the `action` case, a read with no effect.
extension FixtureGatedToolTests: ToolCaseProvider {
    /// The action case.
    static let toolCase = ToolCase("fixture_gated", arguments: ["gate": .literal("action")])
}
