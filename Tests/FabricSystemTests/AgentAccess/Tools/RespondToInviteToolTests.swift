import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `respond_to_invite` (agent access 15.11) through the production composition, the shipped relay and the official MCP
/// SDK: accepting bob's invitation joins alice and declining another leaves it, each as bob reads alice's membership at
/// the server; answering again an invitation already accepted is refused with nothing sent.
@Suite(.scratchDirectory, .serialized)
struct RespondToInviteToolTests {
    /// bob invites alice to two rooms; `accept` of the first succeeds with `joined` and bob reads her joined there,
    /// `decline` of the second succeeds with `declined` and bob reads her gone; a second `accept` of the first is
    /// `not_in_conversation`, since she has joined, and alice's hosts send nothing for it.
    @Test func acceptJoinsAndDeclineLeavesAsBobSees() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let alice = kit.world.alice.user.userID
            var rooms: [RoomId] = []
            try await kit.atServer {
                for _ in 0..<2 {
                    rooms.append(try await kit.createRoom(by: kit.world.bob, ["invite": [.string(alice.rawValue)]]))
                }
            }
            let accepted = rooms[0]
            let declined = rooms[1]

            // Act
            let accept = try await kit.callReadingItsNews(
                "respond_to_invite", ["conversation": .string(accepted.rawValue), "response": "accept"], through: client)
            let joined = try await kit.report(of: accept, through: client)
            let decline = try await kit.callReadingItsNews(
                "respond_to_invite", ["conversation": .string(declined.rawValue), "response": "decline"], through: client)
            let left = try await kit.report(of: decline, through: client)
            let bobSeesJoined = try await kit.membership(of: alice, in: accepted, as: kit.world.bob)
            let bobSeesLeft = try await kit.membership(of: alice, in: declined, as: kit.world.bob)
            let mark = try await kit.requestMark()
            let again = try await client.callTool(
                "respond_to_invite", arguments: ["conversation": .string(accepted.rawValue), "response": "accept", "wait_seconds": 0])
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try joined.decode(String.self, at: "state") == "succeeded")
            #expect(try joined.member("outcome").decode(String.self, at: "membership") == "joined")
            #expect(try joined.member("outcome").decode(String.self, at: "conversation") == accepted.rawValue)
            #expect(try left.decode(String.self, at: "state") == "succeeded")
            #expect(try left.member("outcome").decode(String.self, at: "membership") == "declined")
            #expect(bobSeesJoined == "join")
            #expect(bobSeesLeft == "leave")
            #expect(ToolCallAnswer(again) == ToolCallAnswer(isError: true, leadingCode: "not_in_conversation"))
            #expect(requests.isEmpty)
        }
    }

    /// bob invites alice to an unencrypted room and turns encryption on before she answers, so her invitation's stripped
    /// state still shows no encryption: with "Include encrypted conversations" off, accepting succeeds, `joined`, without
    /// the room's ID and with `hidden_by_grant: true`, and bob reads alice joined. Turning encryption on makes no news
    /// for an invited alice, so it is not waited on.
    @Test func acceptOfARoomThatTurnedEncryptedIsHiddenByAGrantThatExcludesThem() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, encrypted: .excluded)
            let alice = kit.world.alice.user.userID
            var created: RoomId?
            try await kit.atServer {
                created = try await kit.createRoom(by: kit.world.bob, ["invite": [.string(alice.rawValue)]])
            }
            let room = try #require(created)
            _ = try await kit.rig.tenant.request(
                RawAdminRequest(method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.encryption/", body: ["algorithm": "m.megolm.v1.aes-sha2"]),
                as: kit.world.bob
            ).requiring(status: 200..<300, path: "encryption")

            // Act
            let call = try await kit.callReadingItsNews("respond_to_invite", ["conversation": .string(room.rawValue), "response": "accept"], through: client)
            let report = try await kit.report(of: call, through: client)
            let bobSees = try await kit.membership(of: alice, in: room, as: kit.world.bob)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "membership") == "joined")
            #expect(try report.member("outcome").decode(Bool.self, at: "hidden_by_grant"))
            #expect((try? report.member("outcome").decode(String.self, at: "conversation")) == nil)
            #expect(bobSees == "join")
        }
    }
}

/// What the generic tests need to call `respond_to_invite` (agent access 17.4): the acceptance of bob's invitation back
/// into a scratch room alice left. Its effect is read from the request log, not by counting member events as alice
/// reads them: while she is only invited the server shows her none of the events after her leave, so a count taken
/// then and after the join differs by more than the one join.
extension RespondToInviteToolTests: ToolCaseProvider {
    /// The acceptance.
    static let toolCase = ToolCase(
        "respond_to_invite", arguments: ["conversation": .room(.scratch), "response": .literal("accept")],
        setup: { kit, rooms in try await kit.leaveAndReinviteAtServer(try rooms.room(.scratch)) })
}
