import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `join_conversation` (agent access 15.10) through the production composition, the shipped relay and the official MCP
/// SDK: a join by alias of a public room bob made joins alice once, as bob reads the room's members at the server, and
/// the same call again is `already_done` with nothing sent.
@Suite(.scratchDirectory, .serialized)
struct JoinConversationToolTests {
    /// The join by alias succeeds with the room's ID and `joined`, the call waiting for its operation's end; bob reads
    /// alice among the joined members, with one member event of hers; the second call answers `already_done` with the
    /// room, and alice's hosts send nothing. It runs with each host as the owner (`callWaitingForItsEnd`).
    @Test(arguments: MCPOwner.allCases)
    func joinByAliasJoinsOnceThenIsAlreadyDone(owner: MCPOwner) async throws {
        try await MCPScenario.with(owner: owner) { kit in
            let client = try await kit.client(.readAndSend, asks: .nothing)
            let local = kit.rig.tenant.name("join")
            let room = try await kit.createRoom(by: kit.world.bob, ["preset": "public_chat", "room_alias_name": .string(local)])
            let alias = "#\(local):\(kit.rig.tenant.serverName)"
            let arguments: JSONObject = ["conversation": .string(alias)]

            let report = try await kit.callWaitingForItsEnd("join_conversation", arguments, through: client)
            let members = try await kit.joinedMembers(of: room)
            let events = try await kit.memberEvents(of: kit.world.alice.user.userID, in: room)
            let mark = try await kit.requestMark()
            let again = try await client.callTool("join_conversation", arguments: arguments.merging(["wait_seconds": 0])).member("structured")
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            let beforeSend = try await kit.listenerMarks()
            let sent = try await kit.callWaitingForItsEnd("send_message", arguments.merging(["markdown": "Sent by alias"]), through: client)
            let messages = try await kit.rig.messages(in: room, as: kit.world.bob)
            let lookups = try await kit.requests(since: beforeSend) { $0.path.contains("/directory/room/") }
            try await client.disconnect()
            await client.stop()

            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "conversation") == room.rawValue)
            #expect(try report.member("outcome").decode(String.self, at: "membership") == "joined")
            #expect(members.contains(kit.world.alice.user.userID.rawValue))
            #expect(events == ["join"])
            #expect(try again.decode(Bool.self, at: "already_done"))
            #expect(try again.member("outcome").decode(String.self, at: "conversation") == room.rawValue)
            #expect(requests.isEmpty)
            #expect(lookups.isEmpty)
            #expect(messages.last?.body == "Sent by alias")
            #expect(try messages.last?.event == sent.member("outcome").decode(String.self, at: "event_id"))
        }
    }

    /// A join by room ID with an explicit `via` list joins a public room through those servers (the join request
    /// carries them), and a join by room ID of a room bob invited alice to accepts the invitation; bob reads alice joined
    /// in both.
    @Test func joinByRoomIdThroughViaAndOfAnInvitedRoom() async throws {
        try await MCPScenario.with { kit in
            let client = try await kit.client(.readAndSend, asks: .nothing)
            let alice = kit.world.alice.user.userID
            let open = try await kit.createRoom(by: kit.world.bob, ["preset": "public_chat"])
            var invited: RoomId?
            try await kit.atServer {
                invited = try await kit.createRoom(by: kit.world.bob, ["invite": [.string(alice.rawValue)]])
            }
            let invitation = try #require(invited)
            let server = kit.rig.tenant.serverName
            let marks = try await kit.listenerMarks()

            let viaCall = try await kit.callReadingItsNews(
                "join_conversation", ["conversation": .string(open.rawValue), "via": [.string(server)]], through: client)
            let viaReport = try await kit.report(of: viaCall, through: client)
            let joins = try await kit.requests(since: marks) { $0.method == "POST" && $0.path.contains("/join/") }
            let inviteCall = try await kit.callReadingItsNews("join_conversation", ["conversation": .string(invitation.rawValue)], through: client)
            let inviteReport = try await kit.report(of: inviteCall, through: client)
            let bobSeesOpen = try await kit.membership(of: alice, in: open, as: kit.world.bob)
            let bobSeesInvited = try await kit.membership(of: alice, in: invitation, as: kit.world.bob)
            try await client.disconnect()
            await client.stop()

            #expect(try viaReport.decode(String.self, at: "state") == "succeeded")
            #expect(try viaReport.member("outcome").decode(String.self, at: "conversation") == open.rawValue)
            #expect(joins.map { $0.query["via"] ?? $0.query["server_name"] } == [server])
            #expect(try inviteReport.decode(String.self, at: "state") == "succeeded")
            #expect(try inviteReport.member("outcome").decode(String.self, at: "conversation") == invitation.rawValue)
            #expect(bobSeesOpen == "join")
            #expect(bobSeesInvited == "join")
        }
    }

    /// With "Include encrypted conversations" off, a join of bob's public encrypted room succeeds, `joined`, without the
    /// room's ID and with `hidden_by_grant: true`; bob reads alice joined. The room is made at the server with no wait for
    /// news: alice is not in it, so her app has none to read.
    @Test func joinOfAnEncryptedRoomIsHiddenByAGrantThatExcludesThem() async throws {
        try await MCPScenario.with { kit in
            let client = try await kit.client(.readAndSend, encrypted: .excluded, asks: .nothing)
            let room = try await kit.createRoom(
                by: kit.world.bob,
                [
                    "preset": "public_chat",
                    "initial_state": [["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]],
                ])

            let call = try await kit.callReadingItsNews("join_conversation", ["conversation": .string(room.rawValue)], through: client)
            let report = try await kit.report(of: call, through: client)
            let bobSees = try await kit.membership(of: kit.world.alice.user.userID, in: room, as: kit.world.bob)
            try await client.disconnect()
            await client.stop()

            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "membership") == "joined")
            #expect(try report.member("outcome").decode(Bool.self, at: "hidden_by_grant"))
            #expect((try? report.member("outcome").decode(String.self, at: "conversation")) == nil)
            #expect(bobSees == "join")
        }
    }

    /// With "Ask before joining conversations" on, a join of bob's public room waits for the user: the call answers
    /// `waiting`, one `joining` step is posted naming the conversation, and nothing reaches the server, which shows alice
    /// in no membership there. Once the user allows it, alice joins exactly once and the operation succeeds.
    @Test func joinWaitsForTheUserWhenAskIsOn() async throws {
        try await MCPScenario.with { kit in
            let client = try await kit.client(.readAndSend, asks: .only(.joining))
            let room = try await kit.createRoom(by: kit.world.bob, ["preset": "public_chat"])
            let mark = try await kit.requestMark()

            let call = try await client.callTool("join_conversation", arguments: ["conversation": .string(room.rawValue), "wait_seconds": 0]).member("structured")
            try await kit.settle()
            let beforeAllow = try await kit.stateChangingRequests(since: mark)
            let membersBefore = try await kit.joinedMembers(of: room)
            let steps = try kit.postedSteps()
            let rows = try await kit.stepRows()
            for step in steps {
                try await kit.answerStepAndReadItsNews(step)
            }
            let report = try await kit.report(of: call, through: client)
            let events = try await kit.memberEvents(of: kit.world.alice.user.userID, in: room)
            try await client.disconnect()
            await client.stop()

            #expect(try call.decode(String.self, at: "state") == "waiting")
            #expect(beforeAllow.isEmpty)
            #expect(!membersBefore.contains(kit.world.alice.user.userID.rawValue))
            #expect(steps.count == 1)
            #expect(rows == [["conversation": room.rawValue]])
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "conversation") == room.rawValue)
            #expect(events == ["join"])
        }
    }

    /// With "Ask before joining conversations" on, a join of the plain room alice has joined answers `already_done`
    /// before any step: no step is posted and nothing is sent.
    @Test func joinOfAJoinedRoomAsksNothingWhenAskIsOn() async throws {
        try await MCPScenario.with { kit in
            let client = try await kit.client(.readAndSend, asks: .only(.joining))
            let mark = try await kit.requestMark()

            let report = try await client.callTool(
                "join_conversation", arguments: ["conversation": .string(kit.world.plainRoom.rawValue), "wait_seconds": 0]
            ).member("structured")
            try await kit.settle()
            let steps = try kit.postedSteps()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            #expect(try report.decode(Bool.self, at: "already_done"))
            #expect(try report.member("outcome").decode(String.self, at: "conversation") == kit.world.plainRoom.rawValue)
            #expect(steps.isEmpty)
            #expect(requests.isEmpty)
        }
    }

    /// bob bans alice from his public room before she joins: the join ends `failed` with `not_permitted` (the server's
    /// `M_FORBIDDEN`), and the refused join leaves the room's lane (alice's store holds no membership change
    /// any more), so nothing of the room waits behind it.
    @Test func joinWhileBannedFailsWithForbidden() async throws {
        try await MCPScenario.with { kit in
            let client = try await kit.client(.readAndSend, asks: .nothing)
            let room = try await kit.createRoom(by: kit.world.bob, ["preset": "public_chat"])
            _ = try await kit.rig.tenant.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/ban", body: ["user_id": .string(kit.world.alice.user.userID.rawValue)]),
                as: kit.world.bob
            ).requiring(status: 200..<300, path: "ban")

            let call = try await client.callTool("join_conversation", arguments: ["conversation": .string(room.rawValue), "wait_seconds": 0]).member("structured")
            try await kit.settle()
            let report = try await kit.report(of: call, through: client)
            let intents = try await kit.ownerIntentKinds()
            try await client.disconnect()
            await client.stop()

            #expect(try report.decode(String.self, at: "state") == "failed")
            #expect(try report.member("failure").decode(String.self, at: "code") == "not_permitted")
            #expect(!intents.contains("sync.membership"))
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

    /// alice lets anyone in `room`, which she created, invite, leaves it at the server, and bob invites her back with a
    /// reason (a setup value, so AA-G17 reads it as a marker); the app reads the news, so alice then holds a pending
    /// invitation.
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
                RawAdminRequest(
                    method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/invite",
                    body: ["user_id": .string(world.alice.user.userID.rawValue), "reason": .string(value(of: .tenantName("Invitation reason")))]),
                as: world.bob
            ).requiring(status: 200..<300, path: "invite")
        }
    }
}
