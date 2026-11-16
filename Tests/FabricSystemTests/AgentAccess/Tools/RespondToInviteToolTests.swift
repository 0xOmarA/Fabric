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
    /// `no_pending_invite`, since she has joined, and alice's hosts send nothing for it. Each answer waits for its
    /// operation's end, and the test runs with each host as the owner (`callWaitingForItsEnd`).
    @Test(arguments: MCPOwner.allCases)
    func acceptJoinsAndDeclineLeavesAsBobSees(owner: MCPOwner) async throws {
        try await MCPScenario.with(owner: owner) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, asks: .nothing)
            let alice = kit.world.alice.user.userID
            var rooms: [RoomId] = []
            try await kit.atServerForTheOwner {
                for _ in 0..<2 {
                    rooms.append(try await kit.createRoom(by: kit.world.bob, ["invite": [.string(alice.rawValue)]]))
                }
            }
            let accepted = rooms[0]
            let declined = rooms[1]

            // Act
            let joined = try await kit.callWaitingForItsEnd("respond_to_invite", ["conversation": .string(accepted.rawValue), "response": "accept"], through: client)
            let left = try await kit.callWaitingForItsEnd("respond_to_invite", ["conversation": .string(declined.rawValue), "response": "decline"], through: client)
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
            #expect(ToolCallAnswer(again) == ToolCallAnswer(isError: true, leadingCode: "no_pending_invite"))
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
            let client = try await kit.client(.readAndSend, encrypted: .excluded, asks: .nothing)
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

    /// With no invitation pending the answer says so, also for the usual reasons there is none: accepting the plain room
    /// alice joined, and declining it, a scratch room she left, and a room whose invitation bob withdrew (he removed her
    /// before she answered) are all `no_pending_invite`, since the grant's resolver names a room the user left (4.10),
    /// while a room ID her store does not hold is `conversation_not_found`; alice's hosts send nothing.
    @Test func respondingToAMissingInvitationSaysSo() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, asks: .nothing)
            let alice = kit.world.alice.user.userID
            let left = try kit.scratchRoom()
            try await kit.atServer {
                _ = try await kit.rig.tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(left.rawValue)/leave", body: [:]), as: kit.world.alice.user)
                    .requiring(status: 200..<300, path: "leave")
            }
            var invited: RoomId?
            try await kit.atServer {
                invited = try await kit.createRoom(by: kit.world.bob, ["invite": [.string(alice.rawValue)]])
            }
            let withdrawn = try #require(invited)
            try await kit.atServer {
                _ = try await kit.rig.tenant.request(
                    RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(withdrawn.rawValue)/kick", body: ["user_id": .string(alice.rawValue)]),
                    as: kit.world.bob
                ).requiring(status: 200..<300, path: "kick")
            }
            let unknown = "!\(kit.rig.tenant.name("nowhere")):\(kit.rig.tenant.serverName)"
            let mark = try await kit.requestMark()

            // Act
            let joined = try await client.callTool(
                "respond_to_invite", arguments: ["conversation": .string(kit.world.plainRoom.rawValue), "response": "accept", "wait_seconds": 0])
            let declinedJoined = try await client.callTool(
                "respond_to_invite", arguments: ["conversation": .string(kit.world.plainRoom.rawValue), "response": "decline", "wait_seconds": 0])
            let wasLeft = try await client.callTool("respond_to_invite", arguments: ["conversation": .string(left.rawValue), "response": "decline", "wait_seconds": 0])
            let wasWithdrawn = try await client.callTool(
                "respond_to_invite", arguments: ["conversation": .string(withdrawn.rawValue), "response": "accept", "wait_seconds": 0])
            let never = try await client.callTool("respond_to_invite", arguments: ["conversation": .string(unknown), "response": "accept", "wait_seconds": 0])
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(ToolCallAnswer(joined) == ToolCallAnswer(isError: true, leadingCode: "no_pending_invite"))
            #expect(ToolCallAnswer(declinedJoined) == ToolCallAnswer(isError: true, leadingCode: "no_pending_invite"))
            #expect(ToolCallAnswer(wasLeft) == ToolCallAnswer(isError: true, leadingCode: "no_pending_invite"))
            #expect(ToolCallAnswer(wasWithdrawn) == ToolCallAnswer(isError: true, leadingCode: "no_pending_invite"))
            #expect(ToolCallAnswer(never) == ToolCallAnswer(isError: true, leadingCode: "conversation_not_found"))
            #expect(requests.isEmpty)
        }
    }

    /// With "Ask before joining conversations" on, accepting bob's invitation waits for the user: the call answers
    /// `waiting`, one `joining` step is posted naming the conversation and bob as the one who invited, and nothing
    /// reaches the server; declining another of his invitations meanwhile asks nothing and is sent at once. Once the
    /// user allows the acceptance, alice joins and the operation succeeds.
    @Test func acceptWaitsForTheUserWhenAskIsOnAndDeclineDoesNot() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, asks: .only(.joining))
            let alice = kit.world.alice.user.userID
            var rooms: [RoomId] = []
            try await kit.atServer {
                for _ in 0..<2 {
                    rooms.append(try await kit.createRoom(by: kit.world.bob, ["invite": [.string(alice.rawValue)]]))
                }
            }
            let accepted = rooms[0]
            let declined = rooms[1]
            let mark = try await kit.requestMark()

            // Act
            let accept = try await client.callTool(
                "respond_to_invite", arguments: ["conversation": .string(accepted.rawValue), "response": "accept", "wait_seconds": 0]
            ).member("structured")
            try await kit.settle()
            let beforeAllow = try await kit.stateChangingRequests(since: mark)
            let rows = try await kit.stepRows()
            let decline = try await kit.callReadingItsNews("respond_to_invite", ["conversation": .string(declined.rawValue), "response": "decline"], through: client)
            let left = try await kit.report(of: decline, through: client)
            let steps = try kit.postedSteps()
            for step in steps {
                try await kit.answerStepAndReadItsNews(step)
            }
            let joined = try await kit.report(of: accept, through: client)
            let bobSeesJoined = try await kit.membership(of: alice, in: accepted, as: kit.world.bob)
            let bobSeesLeft = try await kit.membership(of: alice, in: declined, as: kit.world.bob)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try accept.decode(String.self, at: "state") == "waiting")
            #expect(beforeAllow.isEmpty)
            #expect(rows == [["conversation": accepted.rawValue, "invitedBy": kit.world.bob.userID.rawValue]])
            #expect(steps.count == 1)
            #expect(try left.member("outcome").decode(String.self, at: "membership") == "declined")
            #expect(try joined.decode(String.self, at: "state") == "succeeded")
            #expect(try joined.member("outcome").decode(String.self, at: "membership") == "joined")
            #expect(bobSeesJoined == "join")
            #expect(bobSeesLeft == "leave")
        }
    }

    /// The server answers alice's decline of bob's invitation `404 M_NOT_FOUND`, and the member event Fabric reads back
    /// still states the invitation, so the refusal stands (the test's answers at alice's listener stand in for a server
    /// that lost the room): the operation ends `failed` with `invitation_gone`, the invitation is dismissed locally (the
    /// failure reads the dismissal), and the refused leave is off the room's lane (alice's store holds no membership
    /// change any more).
    @Test func declineThenDismissOn404() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, asks: .nothing)
            var invited: RoomId?
            try await kit.atServer {
                invited = try await kit.createRoom(by: kit.world.bob, ["invite": [.string(kit.world.alice.user.userID.rawValue)]])
            }
            let room = try #require(invited)
            try await kit.refuseAtOwner(.post, path: "^/_matrix/client/v3/rooms/[^/]+/leave$", status: 404, code: "M_NOT_FOUND")
            _ = try await kit.owningHost.listener.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/v3/rooms/[^/]+/state/m\\.room\\.member/"),
                .replace(ReplacementResponse(status: 200, body: .json(["membership": "invite"])), forward: .never), times: 1)

            // Act
            let call = try await client.callTool("respond_to_invite", arguments: ["conversation": .string(room.rawValue), "response": "decline", "wait_seconds": 0])
                .member("structured")
            try await kit.settle()
            let report = try await kit.report(of: call, through: client)
            let intents = try await kit.ownerIntentKinds()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "failed")
            #expect(try report.member("failure").decode(String.self, at: "code") == "invitation_gone")
            #expect(!intents.contains("sync.membership"))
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
