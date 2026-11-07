import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_room_gated` (agent access 7.9, 5.6) through the production composition serving the fixture catalog: each
/// `RoomGate` case is checked at call time against the room's facts as alice's store holds them, a case that holds
/// answers `alreadyDone` with the gate and submits nothing, one that fails is refused with the fact of its own key, and
/// `send_state` sets the fixture state event once the user allows its step. Every call passes `wait_seconds: 0`, so a
/// fault ends a test at once rather than at the MCP peer's read timeout.
@Suite(.scratchDirectory, .serialized)
struct FixtureRoomGatedToolTests {
    /// In the plain room bob created, alice may send messages and invite (the spec's default invite level is 0):
    /// `send_event` and `power_invite` answer `alreadyDone` with their gate, and `membership` (invited only) is refused as
    /// `not_in_conversation`, since alice has joined; nothing is stored.
    @Test func heldGateCasesAnswerAlreadyDoneInThePlainRoom() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = JSONValue.string(kit.world.plainRoom.rawValue)

            // Act
            let send = try await client.callTool("fixture_room_gated", arguments: ["conversation": room, "gate": "send_event", "wait_seconds": 0])
            let invite = try await client.callTool("fixture_room_gated", arguments: ["conversation": room, "gate": "power_invite", "wait_seconds": 0])
            let invitedOnly = ToolCallAnswer(
                try await client.callTool("fixture_room_gated", arguments: ["conversation": room, "gate": "membership", "wait_seconds": 0]))
            let operations = try await kit.agentOperationTools()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try send.member("structured").decode(Bool.self, at: "already_done"))
            #expect(try send.member("structured").member("outcome").member("result").decode(String.self, at: "gate") == "send_event")
            #expect(try invite.member("structured").member("outcome").member("result").decode(String.self, at: "gate") == "power_invite")
            #expect(invitedOnly == ToolCallAnswer(isError: true, leadingCode: "not_in_conversation"))
            #expect(operations.isEmpty)
        }
    }

    /// In the plain room alice's level is 0 and kick, ban and redact need the default 50, so each of those cases is
    /// refused as `not_permitted_in_conversation` with the fact of its own key, and nothing is stored.
    @Test func powerCasesAreRefusedWithoutThePower() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = JSONValue.string(kit.world.plainRoom.rawValue)

            // Act
            var refused: [ToolCallRefusal?] = []
            for power in ["power_kick", "power_ban", "power_redact"] {
                refused.append(
                    ToolCallRefusal(
                        try await client.callTool("fixture_room_gated", arguments: ["conversation": room, "gate": .string(power), "wait_seconds": 0])))
            }
            let operations = try await kit.agentOperationTools()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(
                refused == ["kick", "ban", "redact"].map { ToolCallRefusal(code: "not_permitted_in_conversation", fact: "power:\($0):50/0") })
            #expect(operations.isEmpty)
        }
    }

    /// In the separated room alice holds 50: `power_invite` (0) and `power_kick` (50) hold and answer `alreadyDone` with
    /// their gate, while `power_ban` and `power_redact` (75) are refused with `power:ban:75/50` and `power:redact:75/50`.
    /// Each case reads its own key, so a gate that reads another's gives the wrong answer here.
    @Test func eachPowerCaseHoldsOrIsRefusedByItsOwnKey() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = JSONValue.string(kit.world.separatedRoom.rawValue)

            // Act
            var held: [String] = []
            for power in ["power_invite", "power_kick"] {
                let answer = try await client.callTool("fixture_room_gated", arguments: ["conversation": room, "gate": .string(power), "wait_seconds": 0])
                held.append(try answer.member("structured").member("outcome").member("result").decode(String.self, at: "gate"))
            }
            var refused: [ToolCallRefusal?] = []
            for power in ["power_ban", "power_redact"] {
                refused.append(
                    ToolCallRefusal(
                        try await client.callTool("fixture_room_gated", arguments: ["conversation": room, "gate": .string(power), "wait_seconds": 0])))
            }
            let operations = try await kit.agentOperationTools()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(held == ["power_invite", "power_kick"])
            #expect(
                refused == [
                    ToolCallRefusal(code: "not_permitted_in_conversation", fact: "power:ban:\(SeparatedPowers.ban)/\(SeparatedPowers.alice)"),
                    ToolCallRefusal(code: "not_permitted_in_conversation", fact: "power:redact:\(SeparatedPowers.redact)/\(SeparatedPowers.alice)"),
                ])
            #expect(operations.isEmpty)
        }
    }

    /// In a scratch room alice created, `power_kick` holds; `send_state` waits for its step, and once allowed the
    /// fixture state event is in the room's state at the server and the operation reads `succeeded` with that event.
    @Test func sendStateSetsTheFixtureStateOnceAllowed() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = try kit.scratchRoom()

            // Act
            let kick = try await client.callTool("fixture_room_gated", arguments: ["conversation": .string(room.rawValue), "gate": "power_kick", "wait_seconds": 0])
            let call = try await client.callTool(
                "fixture_room_gated", arguments: ["conversation": .string(room.rawValue), "gate": "send_state", "wait_seconds": 0])
            try await kit.settle()
            let steps = try kit.postedSteps()
            for step in steps {
                try await kit.answerStepAndReadItsNews(step)
            }
            let operation = try call.member("structured").decode(String.self, at: "operation")
            let report = try await client.callTool("get_operation", arguments: ["operation": .string(operation)]).member("structured")
            let state = try await kit.rig.state(of: room, as: kit.world.alice.user).filter { $0.type == "app.fabric.fixture" }
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try kick.member("structured").decode(Bool.self, at: "already_done"))
            #expect(steps.count == 1)
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").member("result").decode(String.self, at: "gate") == "send_state")
            #expect(try [report.member("outcome").member("result").decode(String.self, at: "event_id")] == state.map(\.event))
        }
    }

    /// Once the fixture state holds its content, `send_state` again answers `already_done` from the stored state, its
    /// outcome the gate that held and no event, since this call set none: no step is posted, no state-changing request
    /// is sent and the room holds still one fixture state event, as the tool's idempotent effect promises.
    @Test func sendStateOnceHeldIsAlreadyDoneWithoutAStep() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = try kit.scratchRoom()
            let arguments: JSONObject = ["conversation": .string(room.rawValue), "gate": "send_state", "wait_seconds": 0]
            _ = try await client.callTool("fixture_room_gated", arguments: arguments)
            try await kit.settle()
            for step in try kit.postedSteps() {
                try await kit.answerStepAndReadItsNews(step)
            }
            let steps = try kit.postedSteps()
            let mark = try await kit.requestMark()

            // Act
            let again = try await client.callTool("fixture_room_gated", arguments: arguments).member("structured")
            try await kit.settle()
            let stepsAfter = try kit.postedSteps()
            let requests = try await kit.stateChangingRequests(since: mark)
            let events = try await kit.roomEvents(in: room).filter { $0.type == "app.fabric.fixture" }
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try again.decode(Bool.self, at: "already_done"))
            #expect(try again.member("outcome").member("result").value() == ["gate": "send_state"])
            #expect(stepsAfter == steps)
            #expect(requests.isEmpty)
            #expect(events == [ServerEvent(type: "app.fabric.fixture", isState: true)])
        }
    }
}

/// What the generic tests need to call `fixture_room_gated` (agent access 17.4): `send_state` in a scratch room, the
/// only case that writes, whose effect is the fixture state event.
extension FixtureRoomGatedToolTests: ToolCaseProvider {
    /// The fixture state in a scratch room.
    static let toolCase = ToolCase(
        "fixture_room_gated", arguments: ["conversation": .room(.scratch), "gate": .literal("send_state")],
        effect: .stateEvent("app.fabric.fixture", in: .scratch))
}
