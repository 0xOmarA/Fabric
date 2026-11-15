import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `rename_conversation` (agent access 5.11, 15.14) through the production composition, the shipped relay and the
/// official MCP SDK: a rename of a room alice holds the power in reaches the room's state as bob reads it, the same name
/// again is `already_done` with nothing sent, and a room where alice lacks the power for `m.room.name` is refused with
/// that power's fact before anything is sent.
@Suite(.scratchDirectory, .serialized)
struct RenameConversationToolTests {
    /// In a scratch room alice created, the rename succeeds with the name event bob then reads as the room's
    /// `m.room.name`; the second call answers `already_done` with no event; in the plain room bob created, where
    /// alice's level is 0 and state needs 50, the rename is `not_permitted_in_conversation` with `power:m.room.name:50/0`;
    /// alice's hosts send nothing for either. The rename waits for its operation's end, and the test runs with each host
    /// as the owner (`callWaitingForItsEnd`).
    @Test(arguments: MCPOwner.allCases)
    func renameReachesBobThenIsAlreadyDoneAndIsRefusedWithoutPower(owner: MCPOwner) async throws {
        try await MCPScenario.with(owner: owner) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, asks: .nothing)
            let room = try kit.scratchRoom()
            let name = "Renamed by the agent"
            let arguments: JSONObject = ["conversation": .string(room.rawValue), "name": .string(name)]

            // Act
            let report = try await kit.callWaitingForItsEnd("rename_conversation", arguments, through: client)
            let state = try await kit.rig.state(of: room, as: kit.world.bob).first { $0.type == "m.room.name" }
            let content = try await kit.stateContent("m.room.name", in: room, as: kit.world.bob)
            let mark = try await kit.requestMark()
            let again = try await client.callTool("rename_conversation", arguments: arguments.merging(["wait_seconds": 0])).member("structured")
            let refused = try await client.callTool(
                "rename_conversation", arguments: ["conversation": .string(kit.world.plainRoom.rawValue), "name": .string(name), "wait_seconds": 0])
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "event_id") == state?.event)
            #expect(try content.decode(String.self, at: "name") == name)
            #expect(try again.decode(Bool.self, at: "already_done"))
            #expect((try? again.member("outcome").decode(String.self, at: "event_id")) == nil)
            #expect(ToolCallRefusal(refused) == ToolCallRefusal(code: "not_permitted_in_conversation", fact: "power:m.room.name:50/0"))
            #expect(requests.isEmpty)
        }
    }

    /// alice loses the power between the gate's check and the send: the server refuses the name with `M_FORBIDDEN` (the
    /// test's refusal at alice's listener stands in for the power change), the operation ends `failed` with
    /// `not_permitted`, and the refused name is off the room's lane: a message sent into the room next goes out at once,
    /// instead of waiting behind a failed head nothing in the window could retry or cancel.
    @Test func renameLosingPowerAfterTheCheckFailsAndFreesTheRoom() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, asks: .nothing)
            let room = try kit.scratchRoom()
            try await kit.refuseAtOwner(.put, path: "^/_matrix/client/v3/rooms/[^/]+/state/m\\.room\\.name/?$", status: 403, code: "M_FORBIDDEN")

            // Act
            let call = try await client.callTool(
                "rename_conversation", arguments: ["conversation": .string(room.rawValue), "name": "Never applied", "wait_seconds": 0]
            ).member("structured")
            try await kit.settle()
            let report = try await kit.report(of: call, through: client)
            let intents = try await kit.ownerIntentKinds()
            let mark = try await kit.requestMark()
            let send = try await client.callTool("send_message", arguments: ["conversation": .string(room.rawValue), "markdown": "Still here", "wait_seconds": 0])
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "failed")
            #expect(try report.member("failure").decode(String.self, at: "code") == "not_permitted")
            #expect(!intents.contains("sync.setState"))
            #expect(!ToolCallAnswer(send).isError)
            #expect(requests.contains { $0.hasPrefix("PUT ") && $0.contains("/send/m.room.message/") })
        }
    }
}

/// What the generic tests need to call `rename_conversation` (agent access 17.4): a new name for a scratch room alice
/// created, whose effect is one new `m.room.name` event there.
extension RenameConversationToolTests: ToolCaseProvider {
    /// The rename.
    static let toolCase = ToolCase(
        "rename_conversation", arguments: ["conversation": .room(.scratch), "name": .literal("Generic case name")],
        effect: .stateEvent("m.room.name", in: .scratch))
}
