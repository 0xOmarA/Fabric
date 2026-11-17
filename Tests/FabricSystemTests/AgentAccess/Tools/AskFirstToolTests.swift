import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// A connected program asks before it does what other people see (owner's rule; agent access 4.2, 4.7), through the
/// production composition, the shipped relay and the official MCP SDK, under the options a new approval starts with:
/// each of `message_person` to someone new, `join_conversation`, `respond_to_invite` (accept and decline),
/// `rename_conversation` and `set_display_name` answers `waiting` with `approval.state` `waiting_for_approval` and the time
/// it lapses; nothing of alice's reaches the server while it waits (her hosts' listener logs no state-changing request)
/// and the other person sees nothing; Don't Allow ends it `cancelled` with `refused_by_user` and nothing reaches the
/// server; the same call again, allowed, happens and the other person sees it. A program approved before the asks
/// existed asks too. `message_person` with no text creates nothing and invites nobody.
@Suite(.scratchDirectory, .serialized)
struct AskFirstToolTests {
    /// `message_person` to carol, whom alice has never messaged, asks; refused, nothing reaches the server and carol is
    /// invited nowhere; allowed, the chat is created with the message and carol is invited to it.
    @Test func messagePersonAsksBeforeMessagingSomeoneNew() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let arguments: JSONObject = ["person": .string(kit.world.carol.userID.rawValue), "markdown": "Hello carol"]

            // Act
            let run = try await Self.askRefuseThenAllow(kit, client, "message_person", arguments)
            let room = try RoomId(try run.allowed.member("outcome").decode(String.self, at: "conversation"))
            let carolInvited = try await kit.membership(of: kit.world.carol.userID, in: room, as: kit.world.alice.user)
            try await client.disconnect()
            await client.stop()

            // Assert
            try Self.expectAskedThenRefused(run)
            #expect(run.invitesBeforeYes.isEmpty)
            #expect(try run.allowed.decode(String.self, at: "state") == "succeeded")
            #expect(try run.allowed.member("outcome").decode(String.self, at: "chat") == "created")
            #expect(carolInvited == "invite")
        }
    }

    /// `join_conversation` of bob's public room asks; refused, alice is not in it; allowed, bob sees her join.
    @Test func joinAsksBeforeJoining() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = try await kit.createRoom(by: kit.world.bob, ["preset": "public_chat"])

            // Act
            let run = try await Self.askRefuseThenAllow(kit, client, "join_conversation", ["conversation": .string(room.rawValue)])
            let bobSees = try await kit.membership(of: kit.world.alice.user.userID, in: room, as: kit.world.bob)
            try await client.disconnect()
            await client.stop()

            // Assert
            try Self.expectAskedThenRefused(run)
            #expect(try run.allowed.decode(String.self, at: "state") == "succeeded")
            #expect(bobSees == "join")
        }
    }

    /// `respond_to_invite` asks before accepting and before declining bob's invitations; refused, bob still sees alice
    /// invited; allowed, he sees her join one and decline the other.
    @Test func respondToInviteAsksBeforeAcceptingAndBeforeDeclining() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let alice = kit.world.alice.user.userID
            var rooms: [RoomId] = []
            try await kit.atServerForTheOwner {
                for _ in 0..<2 {
                    rooms.append(try await kit.createRoom(by: kit.world.bob, ["invite": [.string(alice.rawValue)]]))
                }
            }

            // Act
            let accept = try await Self.askRefuseThenAllow(
                kit, client, "respond_to_invite", ["conversation": .string(rooms[0].rawValue), "response": "accept"])
            let decline = try await Self.askRefuseThenAllow(
                kit, client, "respond_to_invite", ["conversation": .string(rooms[1].rawValue), "response": "decline"], waitingForNews: false)
            try await kit.settle()
            let bobSeesAccepted = try await kit.membership(of: alice, in: rooms[0], as: kit.world.bob)
            let bobSeesDeclined = try await kit.membership(of: alice, in: rooms[1], as: kit.world.bob)
            try await client.disconnect()
            await client.stop()

            // Assert
            try Self.expectAskedThenRefused(accept)
            try Self.expectAskedThenRefused(decline)
            #expect(bobSeesAccepted == "join")
            #expect(bobSeesDeclined == "leave")
        }
    }

    /// With the invitation and joining asks off but "Ask before messaging someone new" on, accepting bob's invitation
    /// still asks: an accept is about all three (`AskRules`), and the import gate refuses one that skipped an ask its
    /// grant holds, so the tool asks first rather than queue a command that would only be refused. Refused, nothing
    /// reaches the server; allowed, bob sees alice join.
    @Test func acceptAsksWhileMessagingSomeoneNewIsAsked() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, asks: AskChoices(notAsked: [.invitations, .joining]))
            let alice = kit.world.alice.user.userID
            var rooms: [RoomId] = []
            try await kit.atServerForTheOwner {
                rooms.append(try await kit.createRoom(by: kit.world.bob, ["invite": [.string(alice.rawValue)]]))
            }
            let room = try #require(rooms.first)

            // Act
            let run = try await Self.askRefuseThenAllow(kit, client, "respond_to_invite", ["conversation": .string(room.rawValue), "response": "accept"])
            let bobSees = try await kit.membership(of: alice, in: room, as: kit.world.bob)
            try await client.disconnect()
            await client.stop()

            // Assert
            try Self.expectAskedThenRefused(run)
            #expect(bobSees == "join")
        }
    }

    /// `rename_conversation` asks; refused, bob sees no new name; allowed, he does.
    @Test func renameAsksBeforeRenaming() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = try kit.scratchRoom()
            let name = "Renamed after asking"

            // Act
            let run = try await Self.askRefuseThenAllow(kit, client, "rename_conversation", ["conversation": .string(room.rawValue), "name": .string(name)])
            let content = try await kit.stateContent("m.room.name", in: room, as: kit.world.bob)
            try await client.disconnect()
            await client.stop()

            // Assert
            try Self.expectAskedThenRefused(run)
            #expect(try content.decode(String.self, at: "name") == name)
        }
    }

    /// `set_display_name` asks; refused, bob reads the old name; allowed, the new one.
    @Test func setDisplayNameAsksBeforeChangingIt() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let alice = kit.world.alice.user.userID
            let name = "Alice After Asking"

            // Act
            let run = try await Self.askRefuseThenAllow(kit, client, "set_display_name", ["display_name": .string(name)])
            let profile = try await kit.rig.tenant.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/profile/\(alice.rawValue)/displayname"), as: kit.world.bob
            ).requiring(status: 200..<300, path: "profile").document().root.decode(String.self, at: "displayname")
            try await client.disconnect()
            await client.stop()

            // Assert
            try Self.expectAskedThenRefused(run)
            #expect(profile == name)
        }
    }

    /// A program approved before the asks existed, its grant stored in the first form with neither ask on (as those
    /// builds' defaults left it), asks before messaging someone new after the upgrade, and nothing reaches the server.
    @Test func programApprovedBeforeTheAsksAsksAfterTheUpgrade() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, asks: .nothing, form: .first)
            let mark = try await kit.requestMark()

            // Act
            let call = try await client.callTool(
                "message_person", arguments: ["person": .string(kit.world.carol.userID.rawValue), "markdown": "Hello carol", "wait_seconds": 0]
            ).member("structured")
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            let steps = try kit.postedSteps()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try call.decode(String.self, at: "state") == "waiting")
            #expect(try call.member("approval").decode(String.self, at: "state") == "waiting_for_approval")
            #expect(requests.isEmpty)
            #expect(steps.count == 1)
        }
    }

    /// `message_person` with no text, even with every ask off, creates no chat and invites nobody: it answers that a
    /// text is needed (`invalid_argument` naming `markdown`), alice's hosts send nothing, and carol has no invitation.
    @Test func messagePersonWithoutTextCreatesNothing() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, asks: .nothing)
            let mark = try await kit.requestMark()

            // Act
            let answer = ToolCallAnswer(try await client.callTool("message_person", arguments: ["person": .string(kit.world.carol.userID.rawValue), "wait_seconds": 0]))
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            let invites = try await Self.invitations(of: kit.world.carol, kit)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(answer == ToolCallAnswer(isError: true, leadingCode: "invalid_argument"))
            #expect(requests.isEmpty)
            #expect(invites.isEmpty)
        }
    }

    /// What one asked call led to.
    struct AskRun {
        /// The first call's answer.
        let asked: JSONView
        /// alice's state-changing requests from the first call to the refusal's report.
        let requestsBeforeYes: [String]
        /// The steps posted for the first call.
        let stepsAsked: Int
        /// The first operation's report after Don't Allow.
        let refused: JSONView
        /// The invitations carol held before the Allow.
        let invitesBeforeYes: [String]
        /// The second call's report after Allow.
        let allowed: JSONView
    }

    /// Calls `tool` with `arguments`, which asks; refuses it and reads its report; calls again and allows that, then
    /// reads the report (after the allowed command's news when `waitingForNews`).
    static func askRefuseThenAllow(
        _ kit: MCPScenario, _ client: MCPClientPeer, _ tool: String, _ arguments: JSONObject, waitingForNews: Bool = true
    ) async throws -> AskRun {
        let mark = try await kit.requestMark()
        let before = try kit.postedSteps()
        let asked = try await client.callTool(tool, arguments: arguments.merging(["wait_seconds": 0])).member("structured")
        try await kit.settle()
        let posted = try kit.postedSteps().filter { !before.contains($0) }
        let first = try #require(posted.last)
        try await kit.answerStep(first, allow: false)
        let handle = try asked.decode(String.self, at: "operation")
        let refused = try await client.callTool("get_operation", arguments: ["operation": .string(handle)]).member("structured")
        let requests = try await kit.stateChangingRequests(since: mark)
        let invites = try await invitations(of: kit.world.carol, kit)
        let second = try await client.callTool(tool, arguments: arguments.merging(["wait_seconds": 0])).member("structured")
        try await kit.settle()
        let next = try #require(try kit.postedSteps().last)
        if waitingForNews {
            try await kit.answerStepAndReadItsNews(next)
        } else {
            try await kit.answerStep(next, allow: true)
        }
        let allowed = try await kit.report(of: second, through: client)
        return AskRun(asked: asked, requestsBeforeYes: requests, stepsAsked: posted.count, refused: refused, invitesBeforeYes: invites, allowed: allowed)
    }

    /// The first call waited for approval, stating when it lapses, one step was posted, nothing reached the server, and
    /// the refusal ended it cancelled, saying the user refused it.
    static func expectAskedThenRefused(_ run: AskRun) throws {
        #expect(try run.asked.decode(String.self, at: "state") == "waiting")
        #expect(try run.asked.member("approval").decode(String.self, at: "state") == "waiting_for_approval")
        #expect((try? run.asked.member("approval").decode(Int64.self, at: "expires_at")) != nil)
        #expect(run.stepsAsked == 1)
        #expect(run.requestsBeforeYes.isEmpty, "\(run.requestsBeforeYes)")
        #expect(try run.refused.decode(String.self, at: "state") == "cancelled")
        #expect(try run.refused.member("approval").decode(String.self, at: "state") == "refused_by_user")
    }

    /// The rooms `user` is invited to, as the server's sync answers them.
    static func invitations(of user: TestAccount, _ kit: MCPScenario) async throws -> [String] {
        let response = try await kit.rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: ["timeout": "0"]), as: user
        ).requiring(status: 200..<300, path: "sync")
        guard let invite = try? response.document().root.member("rooms").member("invite") else {
            return []
        }
        return try invite.members().map(\.key.rawValue)
    }
}
