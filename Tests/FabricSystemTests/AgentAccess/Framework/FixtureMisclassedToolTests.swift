import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_misclassed` (agent access 7.4, 4.2 rule 1; AA-T10's system twin) through the production composition serving
/// the fixture catalog: a tool that declares `membership` and plans a kick (a `moderation` value) is refused as
/// `internal_fault` by `CommandGateway` before anything is stored, so no step is posted, no operation reaches alice's
/// store and bob is still in the room at the server.
@Suite(.scratchDirectory, .serialized)
struct FixtureMisclassedToolTests {
    /// The planned kick of bob answers `internal_fault`; afterwards no step notice was posted, alice's store holds no
    /// agent operation and bob is still joined.
    @Test func planActingOutsideItsDeclaredClassIsRefusedBeforeAnythingIsStored() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = kit.world.plainRoom

            // Act
            let answer = ToolCallAnswer(
                try await client.callTool(
                    "fixture_misclassed", arguments: ["conversation": .string(room.rawValue), "person": .string(kit.world.bob.userID.rawValue)]))
            try await kit.settle()
            let steps = try kit.postedSteps()
            let operations = try await kit.agentOperationTools()
            let members = try await kit.joinedMembers(of: room)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(answer == ToolCallAnswer(isError: true, leadingCode: "internal_fault"))
            #expect(steps.isEmpty)
            #expect(operations.isEmpty)
            #expect(members.contains(kit.world.bob.userID.rawValue))
        }
    }
}

/// What the generic tests need to call `fixture_misclassed` (agent access 17.4): the plain room and bob, and the
/// default oracle, which must see no state-changing request because the plan is refused.
extension FixtureMisclassedToolTests: ToolCaseProvider {
    /// The kick of bob in the plain room.
    static let toolCase = ToolCase("fixture_misclassed", arguments: ["conversation": .room(.plain), "person": .person(.bob)])
}
