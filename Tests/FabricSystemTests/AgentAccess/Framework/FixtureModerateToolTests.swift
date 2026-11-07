import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_moderate` (agent access 7.4, 4.2 rule 4) through the production composition serving the fixture catalog: a
/// `moderation` value of `sync.membership` waits for its Fabric-side step, and once the app's writer allows it the
/// change holds at the server and `get_operation` reads the kind's `{room, person, membership}` success; a value whose
/// state already holds answers `alreadyDone` with no step, and one the account lacks the power for is refused with the
/// fact, both before anything is stored.
@Suite(.scratchDirectory, .serialized)
struct FixtureModerateToolTests {
    /// Kicking bob from a scratch room alice created waits for the step; after the Allow bob has left at the server and,
    /// once the app's sync shows it, the operation reads `succeeded` with bob's `leave`. The app owns the account; the
    /// agent-owned leg needs a step answer that leaves the agent owning, which the kit does not drive yet.
    @Test func allowedKickRemovesThePersonAtTheServer() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = try kit.scratchRoom()
            let bob = kit.world.bob.userID

            // Act
            let call = try await client.callTool(
                "fixture_moderate", arguments: ["conversation": .string(room.rawValue), "person": .string(bob.rawValue), "action": "kick", "wait_seconds": 0])
            try await kit.settle()
            let steps = try kit.postedSteps()
            for step in steps {
                try await kit.answerStepAndReadItsNews(step)
            }
            let operation = try call.member("structured").decode(String.self, at: "operation")
            let report = try await client.callTool("get_operation", arguments: ["operation": .string(operation)]).member("structured")
            let membership = try await kit.membership(of: bob, in: room)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try call.member("structured").decode(String.self, at: "state") == "waiting")
            #expect(steps.count == 1)
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "person") == bob.rawValue)
            #expect(try report.member("outcome").decode(String.self, at: "membership") == "leave")
            #expect(membership == "leave")
        }
    }

    /// Kicking carol, who was never in the room, answers `succeeded` with `already_done` and no handle; no step is posted
    /// and alice's store holds no agent operation.
    @Test func kickOfSomeoneNotInTheRoomIsAlreadyDoneWithNoStep() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = try kit.scratchRoom()

            // Act
            let report = try await client.callTool(
                "fixture_moderate", arguments: ["conversation": .string(room.rawValue), "person": .string(kit.world.carol.userID.rawValue), "action": "kick"]
            ).member("structured")
            try await kit.settle()
            let steps = try kit.postedSteps()
            let operations = try await kit.agentOperationTools()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.decode(Bool.self, at: "already_done"))
            #expect((try? report.decode(String.self, at: "operation")) == nil)
            #expect(steps.isEmpty)
            #expect(operations.isEmpty)
        }
    }

    /// In the plain room bob created, where alice holds no power, a kick of bob is refused as
    /// `not_permitted_in_conversation` before any step, and bob is still joined.
    @Test func kickWithoutThePowerIsRefusedWithTheFact() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = kit.world.plainRoom

            // Act
            let answer = ToolCallAnswer(
                try await client.callTool(
                    "fixture_moderate", arguments: ["conversation": .string(room.rawValue), "person": .string(kit.world.bob.userID.rawValue), "action": "kick"]))
            try await kit.settle()
            let steps = try kit.postedSteps()
            let members = try await kit.joinedMembers(of: room)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(answer == ToolCallAnswer(isError: true, leadingCode: "not_permitted_in_conversation"))
            #expect(steps.isEmpty)
            #expect(members.contains(kit.world.bob.userID.rawValue))
        }
    }
}

/// What the generic tests need to call `fixture_moderate` (agent access 17.4): a kick of bob from a scratch room alice
/// created, whose effect is bob's member event.
extension FixtureModerateToolTests: ToolCaseProvider {
    /// The kick of bob from a scratch room.
    static let toolCase = ToolCase(
        "fixture_moderate", arguments: ["conversation": .room(.scratch), "person": .person(.bob), "action": .literal("kick")],
        effect: .stateEvent("m.room.member", in: .scratch))
}
