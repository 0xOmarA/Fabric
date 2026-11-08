import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `join_conversation` (agent access 15.10) through the production composition, the shipped relay and the official MCP
/// SDK: a join by alias of a public room bob made joins alice once, as bob reads the room's members at the server, and
/// the same call again is `already_done` with nothing sent.
@Suite(.scratchDirectory, .serialized)
struct JoinConversationToolTests {
    /// The join by alias succeeds with the room's ID and `joined`; bob reads alice among the joined members, with one
    /// member event of hers; the second call answers `already_done` with the room, and alice's hosts send nothing.
    @Test func joinByAliasJoinsOnceThenIsAlreadyDone() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let local = kit.rig.tenant.name("join")
            let room = try await kit.createRoom(by: kit.world.bob, ["preset": "public_chat", "room_alias_name": .string(local)])
            let alias = "#\(local):\(kit.rig.tenant.serverName)"
            let arguments: JSONObject = ["conversation": .string(alias)]

            // Act
            let call = try await kit.callReadingItsNews("join_conversation", arguments, through: client)
            let report = try await kit.report(of: call, through: client)
            let members = try await kit.joinedMembers(of: room)
            let events = try await kit.memberEvents(of: kit.world.alice.user.userID, in: room)
            let mark = try await kit.requestMark()
            let again = try await client.callTool("join_conversation", arguments: arguments.merging(["wait_seconds": 0])).member("structured")
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "conversation") == room.rawValue)
            #expect(try report.member("outcome").decode(String.self, at: "membership") == "joined")
            #expect(members.contains(kit.world.alice.user.userID.rawValue))
            #expect(events == ["join"])
            #expect(try again.decode(Bool.self, at: "already_done"))
            #expect(try again.member("outcome").decode(String.self, at: "conversation") == room.rawValue)
            #expect(requests.isEmpty)
        }
    }
}

extension JSONObject {
    /// The object with `other`'s members added, replacing any of the same name.
    func merging(_ other: JSONObject) -> JSONObject {
        var merged = self
        for member in other.members {
            merged[member.key] = member.value
        }
        return merged
    }
}

/// What the generic tests need to call `join_conversation` (agent access 17.4): a join of a scratch room alice opened
/// to anyone and then left, whose effect is her one new member event there.
extension JoinConversationToolTests: ToolCaseProvider {
    /// The join.
    static let toolCase = ToolCase(
        "join_conversation", arguments: ["conversation": .room(.scratch)], effect: .stateEvent("m.room.member", in: .scratch),
        setup: { kit, rooms in try await kit.openAndLeaveAtServer(try rooms.room(.scratch)) })
}

extension MCPScenario {
    /// alice makes `room`, which she created, public and leaves it at the server, and the app reads the news: she may
    /// then join it again with no invitation.
    func openAndLeaveAtServer(_ room: RoomId) async throws {
        try await atServer {
            _ = try await rig.tenant.request(
                RawAdminRequest(method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.join_rules/", body: ["join_rule": "public"]),
                as: world.alice.user
            ).requiring(status: 200..<300, path: "join_rules")
            _ = try await rig.tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/leave", body: [:]), as: world.alice.user)
                .requiring(status: 200..<300, path: "leave")
        }
    }

    /// alice lets anyone in `room`, which she created, invite, leaves it at the server, and bob invites her back; the
    /// app reads the news, so alice then holds a pending invitation.
    func leaveAndReinviteAtServer(_ room: RoomId) async throws {
        try await atServer {
            let path = "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.power_levels/"
            let current = try await rig.tenant.request(RawAdminRequest(method: .get, path: path), as: world.alice.user)
                .requiring(status: 200..<300, path: "power_levels")
            guard case .object(var levels) = try current.document().root.value() else {
                throw WriteToolRunFailure.nothingSubmitted("power_levels", "not an object")
            }
            levels["invite"] = 0
            _ = try await rig.tenant.request(RawAdminRequest(method: .put, path: path, body: .object(levels)), as: world.alice.user)
                .requiring(status: 200..<300, path: "power_levels")
            _ = try await rig.tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/leave", body: [:]), as: world.alice.user)
                .requiring(status: 200..<300, path: "leave")
            _ = try await rig.tenant.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/invite", body: ["user_id": .string(world.alice.user.userID.rawValue)]),
                as: world.bob
            ).requiring(status: 200..<300, path: "invite")
        }
    }
}
