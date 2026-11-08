import FabricCore
import FabricJSON
import FabricRuntime
import FabricNotify
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// `message_person` (agent access 15.8) through the production composition, the shipped relay and the official MCP SDK:
/// a message to carol, whom alice has never messaged, creates one direct chat with the message as its first message,
/// which carol finds at the server; a second message to her reuses that chat; and messaging oneself is refused.
@Suite(.scratchDirectory, .serialized)
struct MessagePersonToolTests {
    /// The first call creates one chat with carol and sends its message once (`created`, with the event); carol is
    /// invited to it as a direct chat and, once she joins, reads alice's one message there. The second call goes into the
    /// same chat (`existing`), and carol then reads both messages, the first one still once. Fabric creates the chat
    /// encrypted, so both reach the server as `m.room.encrypted` events whose content holds no plaintext.
    @Test func messagePersonCreatesOneChatWithCarolThenReusesIt() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let carol = kit.world.carol
            let person: JSONValue = .string(carol.userID.rawValue)

            // Act
            let first = try await kit.callReadingItsNews("message_person", ["person": person, "markdown": "Hello carol"], through: client)
            let created = try await kit.report(of: first, through: client)
            let room = try RoomId(try created.member("outcome").decode(String.self, at: "conversation"))
            let invited = try await kit.membership(of: carol.userID, in: room, as: kit.world.alice.user)
            try await kit.atServer {
                _ = try await kit.rig.tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), as: carol)
                    .requiring(status: 200..<300, path: "join")
            }
            let afterFirst = try await kit.roomEvents(sentBy: kit.world.alice.user.userID, in: room, as: carol)
            let second = try await kit.callReadingItsNews("message_person", ["person": person, "markdown": "Hello again"], through: client)
            let reused = try await kit.report(of: second, through: client)
            let afterSecond = try await kit.roomEvents(sentBy: kit.world.alice.user.userID, in: room, as: carol)
            var atServer: [JSONView] = []
            for event in afterSecond {
                atServer.append(try await kit.serverEvent(event, in: room, as: carol))
            }
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(atServer.count == 2)
            for event in atServer {
                #expect(try event.decode(String.self, at: "type") == "m.room.encrypted")
                #expect((try? event.member("content").decode(String.self, at: "ciphertext")) != nil)
                #expect((try? event.member("content").decode(String.self, at: "body")) == nil)
            }
            #expect(try created.decode(String.self, at: "state") == "succeeded")
            #expect(try created.member("outcome").decode(String.self, at: "chat") == "created")
            #expect(invited == "invite")
            #expect(afterFirst == [try created.member("outcome").decode(String.self, at: "event_id")])
            #expect(try reused.decode(String.self, at: "state") == "succeeded")
            #expect(try reused.member("outcome").decode(String.self, at: "chat") == "existing")
            #expect(try reused.member("outcome").decode(String.self, at: "conversation") == room.rawValue)
            #expect(afterSecond == afterFirst + [try reused.member("outcome").decode(String.self, at: "event_id")])
        }
    }

    /// A message to the account's own ID is `invalid_argument` naming `person`, and alice's hosts send nothing.
    @Test func messagingOneselfIsRefused() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let mark = try await kit.requestMark()

            // Act
            let answer = try await client.callTool(
                "message_person", arguments: ["person": .string(kit.world.alice.user.userID.rawValue), "markdown": "Note to self", "wait_seconds": 0])
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(ToolCallAnswer(answer) == ToolCallAnswer(isError: true, leadingCode: "invalid_argument"))
            #expect(requests.isEmpty)
        }
    }

    /// One client's message to carol creates the chat and another client's message reuses it; each call waits for its
    /// operation's end (`wait_seconds` left out, so 10) and returns `succeeded`, and posts its send notice once its
    /// message reached the server, the creation's included ("Notify me when it sends" is on by default): two clients, so
    /// the 10-minute coalescing of one client's notices in one conversation does not merge them. It runs with each host
    /// as the owner: with the app as owner, the agent reads the app's commits from the app's commit signals, which the
    /// rig carries once its clocks move (`callWaitingForItsEnd`).
    @Test(arguments: MCPOwner.allCases)
    func messagePersonPostsASendNoticeForANewChatAndForAReusedOne(owner: MCPOwner) async throws {
        try await MCPScenario.with(owner: owner) { kit in
            // Arrange
            let first = try await kit.client(.readAndSend)
            let second = try await kit.client(.readAndSend)
            let person: JSONValue = .string(kit.world.carol.userID.rawValue)

            // Act
            let created = try await kit.callWaitingForItsEnd("message_person", ["person": person, "markdown": "Hello carol"], through: first)
            try await kit.settle()
            let afterCreation = try kit.sentNotices()
            let reused = try await kit.callWaitingForItsEnd("message_person", ["person": person, "markdown": "Hello again"], through: second)
            try await kit.settle()
            let afterReuse = try kit.sentNotices()
            for client in [first, second] {
                try await client.disconnect()
                await client.stop()
            }

            // Assert
            #expect(try created.decode(String.self, at: "state") == "succeeded")
            #expect(try created.member("outcome").decode(String.self, at: "chat") == "created")
            #expect(try reused.decode(String.self, at: "state") == "succeeded")
            #expect(try reused.member("outcome").decode(String.self, at: "chat") == "existing")
            #expect(afterCreation.count == 1)
            #expect(afterReuse.count == 2)
        }
    }

    /// With "Include encrypted conversations" off, a message to bob, whose direct chat with alice is encrypted, and a
    /// message to carol, whose chat Fabric would create encrypted, are both `encrypted_conversations_excluded`, and
    /// alice's hosts send nothing: no message into the hidden chat, no chat created beside it, none created for carol.
    @Test func messagePersonRefusesAnEncryptedChatWhenExcluded() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            _ = try await kit.directChat(from: kit.world.bob, encrypted: true, accepted: true)
            let client = try await kit.client(.readAndSend, encrypted: .excluded)
            let mark = try await kit.requestMark()

            // Act
            let toBob = try await client.callTool(
                "message_person", arguments: ["person": .string(kit.world.bob.userID.rawValue), "markdown": "Hello bob", "wait_seconds": 0])
            let toCarol = try await client.callTool(
                "message_person", arguments: ["person": .string(kit.world.carol.userID.rawValue), "markdown": "Hello carol", "wait_seconds": 0])
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(ToolCallAnswer(toBob) == ToolCallAnswer(isError: true, leadingCode: "encrypted_conversations_excluded"))
            #expect(ToolCallAnswer(toCarol) == ToolCallAnswer(isError: true, leadingCode: "encrypted_conversations_excluded"))
            #expect(requests.isEmpty)
        }
    }

    /// A message to carol, whom alice ignores, is `person_blocked`, and one to an ID the server knows no profile of is
    /// `person_not_found`; alice's hosts send nothing for either, so no chat is created.
    @Test func messagePersonToAnIgnoredOrUnknownPersonCreatesNothing() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let carol = kit.world.carol.userID.rawValue
            try await kit.atServer {
                _ = try await kit.rig.tenant.request(
                    RawAdminRequest(
                        method: .put, path: "/_matrix/client/v3/user/\(kit.world.alice.user.userID.rawValue)/account_data/m.ignored_user_list",
                        body: ["ignored_users": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(carol), value: [:])]))]),
                    as: kit.world.alice.user
                ).requiring(status: 200..<300, path: "ignored_user_list")
            }
            let client = try await kit.client(.readAndSend)
            let unknown = "@\(kit.rig.tenant.name("nobody")):\(kit.rig.tenant.serverName)"
            let mark = try await kit.requestMark()

            // Act
            let ignored = try await client.callTool("message_person", arguments: ["person": .string(carol), "markdown": "Hello", "wait_seconds": 0])
            let missing = try await client.callTool("message_person", arguments: ["person": .string(unknown), "markdown": "Hello", "wait_seconds": 0])
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(ToolCallAnswer(ignored) == ToolCallAnswer(isError: true, leadingCode: "person_blocked"))
            #expect(ToolCallAnswer(missing) == ToolCallAnswer(isError: true, leadingCode: "person_not_found"))
            #expect(requests.isEmpty)
        }
    }

    /// bob's direct invitation is pending: a message to him accepts it and the message follows the join as its first
    /// message (`accepted_invite`, the chat named, the message's event); bob reads alice joined and her one message, the
    /// text he was sent; opening the chat again with no message is `already_done` with the chat, now `existing`, and
    /// alice's hosts send nothing for it.
    @Test func messagePersonAcceptsAPendingInvitationFromThePerson() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let room = try await kit.directChat(from: kit.world.bob, encrypted: false, accepted: false)
            let client = try await kit.client(.readAndSend)
            let bob: JSONValue = .string(kit.world.bob.userID.rawValue)

            // Act
            let call = try await kit.callReadingItsNews("message_person", ["person": bob, "markdown": "Running late, start without me"], through: client)
            let accepted = try await kit.report(of: call, through: client)
            let bobSees = try await kit.membership(of: kit.world.alice.user.userID, in: room, as: kit.world.bob)
            let messages = try await kit.roomEvents(sentBy: kit.world.alice.user.userID, in: room, as: kit.world.bob)
            var body: String?
            if let event = messages.first {
                body = try await kit.eventContent(event, in: room, as: kit.world.bob).decode(String.self, at: "body")
            }
            let mark = try await kit.requestMark()
            let again = try await client.callTool("message_person", arguments: ["person": bob, "wait_seconds": 0]).member("structured")
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try accepted.decode(String.self, at: "state") == "succeeded")
            #expect(try accepted.member("outcome").decode(String.self, at: "chat") == "accepted_invite")
            #expect(try accepted.member("outcome").decode(String.self, at: "conversation") == room.rawValue)
            #expect(messages == [try accepted.member("outcome").decode(String.self, at: "event_id")])
            #expect(body == "Running late, start without me")
            #expect(bobSees == "join")
            #expect(try again.decode(Bool.self, at: "already_done"))
            #expect(try again.member("outcome").decode(String.self, at: "chat") == "existing")
            #expect(try again.member("outcome").decode(String.self, at: "conversation") == room.rawValue)
            #expect(requests.isEmpty)
        }
    }

    /// Ten new chats in a day are allowed and the eleventh is `rate_limited`: each creation takes a token of the
    /// `newConversation` class (10 a day) besides the send's. The rig's clocks move a minute before the eleventh call, so
    /// the send bucket (10, refilled at 30 a minute) has tokens again and only the new-conversation charge refuses it.
    @Test func eleventhNewConversationOfTheDayIsRateLimited() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            var people: [TestAccount] = []
            for index in 0..<11 {
                people.append(try await kit.rig.tenant.registerUser(prefix: "person\(index)"))
            }

            // Act
            var first: [ToolCallAnswer] = []
            for person in people.prefix(10) {
                first.append(ToolCallAnswer(try await client.callTool("message_person", arguments: ["person": .string(person.userID.rawValue), "wait_seconds": 0])))
            }
            try await kit.rig.advance(by: .seconds(60))
            let eleventh = try await client.callTool("message_person", arguments: ["person": .string(people[10].userID.rawValue), "wait_seconds": 0])
            try await kit.settle()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(first.filter(\.isError).isEmpty)
            #expect(ToolCallAnswer(eleventh) == ToolCallAnswer(isError: true, leadingCode: "rate_limited"))
        }
    }

    /// With no message, a call to carol only opens the chat: `created`, with no event, carol invited to it, and no
    /// message of alice's there.
    @Test func messagePersonWithoutAMessageOnlyOpensTheChat() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let carol = kit.world.carol

            // Act
            let call = try await kit.callReadingItsNews("message_person", ["person": .string(carol.userID.rawValue)], through: client)
            let opened = try await kit.report(of: call, through: client)
            let room = try RoomId(try opened.member("outcome").decode(String.self, at: "conversation"))
            let invited = try await kit.membership(of: carol.userID, in: room, as: kit.world.alice.user)
            let messages = try await kit.roomEvents(sentBy: kit.world.alice.user.userID, in: room, as: kit.world.alice.user)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try opened.decode(String.self, at: "state") == "succeeded")
            #expect(try opened.member("outcome").decode(String.self, at: "chat") == "created")
            #expect((try? opened.member("outcome").decode(String.self, at: "event_id")) == nil)
            #expect(invited == "invite")
            #expect(messages.isEmpty)
        }
    }

    /// With "Ask before messaging someone new" on, a message to carol waits for the user: the call answers `waiting`, one
    /// `first_contact` step is posted, naming carol, whose sheet shows the first message, and nothing reaches the server.
    /// Once the user allows it the chat is created with the message: carol is invited, and once she joins reads alice's
    /// one message. A message into the chat that now exists asks nothing.
    @Test func messagePersonWaitsForTheUserWhenAskIsOn() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend, newPeople: .ask)
            let carol = kit.world.carol
            let person: JSONValue = .string(carol.userID.rawValue)
            let mark = try await kit.requestMark()

            // Act
            let call = try await client.callTool("message_person", arguments: ["person": person, "markdown": "Hello carol", "wait_seconds": 0])
                .member("structured")
            try await kit.settle()
            let beforeAllow = try await kit.stateChangingRequests(since: mark)
            let steps = try kit.postedSteps()
            let sheets = try await kit.stepSheets()
            let rows = try await kit.stepRows()
            for step in steps {
                try await kit.answerStepAndReadItsNews(step)
            }
            let report = try await kit.report(of: call, through: client)
            let room = try RoomId(try report.member("outcome").decode(String.self, at: "conversation"))
            let invited = try await kit.membership(of: carol.userID, in: room, as: kit.world.alice.user)
            try await kit.atServer {
                _ = try await kit.rig.tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), as: carol)
                    .requiring(status: 200..<300, path: "join")
            }
            let messages = try await kit.roomEvents(sentBy: kit.world.alice.user.userID, in: room, as: carol)
            let again = try await client.callTool("message_person", arguments: ["person": person, "markdown": "Hello again", "wait_seconds": 0])
            try await kit.settle()
            let stepsAfter = try kit.postedSteps()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try call.decode(String.self, at: "state") == "waiting")
            #expect(beforeAllow.isEmpty)
            #expect(steps.count == 1)
            #expect(rows == [["person": carol.userID.rawValue]])
            #expect(sheets.map(\.rows) == [["Person": carol.userID.rawValue, "Change": "Start a direct chat", "Message": "message"]])
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "chat") == "created")
            #expect(invited == "invite")
            #expect(messages == [try report.member("outcome").decode(String.self, at: "event_id")])
            #expect(!ToolCallAnswer(again).isError)
            #expect(stepsAfter == steps)
        }
    }

    /// bob invites alice to a direct chat with no encryption and turns encryption on before she answers, so her
    /// invitation's stripped state shows none and the chat is the one DC 9.5 picks. With "Include encrypted
    /// conversations" off, opening the chat with bob accepts the invitation (`accepted_invite`, succeeded) and the answer
    /// withholds the room, now encrypted, that the grant hides: no `conversation`, `hidden_by_grant: true`. bob reads
    /// alice joined. Turning encryption on makes no news for an invited alice, so it is not waited on.
    @Test func messagePersonAcceptingAnInvitationThatTurnedEncryptedWithholdsTheRoom() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let room = try await kit.directChat(from: kit.world.bob, encrypted: false, accepted: false)
            _ = try await kit.rig.tenant.request(
                RawAdminRequest(method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.encryption/", body: ["algorithm": "m.megolm.v1.aes-sha2"]),
                as: kit.world.bob
            ).requiring(status: 200..<300, path: "encryption")
            let client = try await kit.client(.readAndSend, encrypted: .excluded)

            // Act
            let call = try await kit.callReadingItsNews("message_person", ["person": .string(kit.world.bob.userID.rawValue)], through: client)
            let report = try await kit.report(of: call, through: client)
            let bobSees = try await kit.membership(of: kit.world.alice.user.userID, in: room, as: kit.world.bob)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "chat") == "accepted_invite")
            #expect(try report.member("outcome").decode(Bool.self, at: "hidden_by_grant"))
            #expect((try? report.member("outcome").decode(String.self, at: "conversation")) == nil)
            #expect(bobSees == "join")
        }
    }

    /// The same chat that turned encrypted before alice answered, with a message this time: with "Include encrypted
    /// conversations" off, the invitation is accepted but the message, confined to an unencrypted room, is withheld
    /// once the room is known encrypted. The operation ends `failed` with `first_message_withheld`, naming no
    /// conversation; bob reads alice joined and no message of hers in the room. The call waits for its operation's end
    /// (`callWaitingForItsEnd`), which comes after the join's news, once the send learnt the room's encryption.
    @Test func messagePersonWithholdsItsMessageFromAnInvitationThatTurnedEncrypted() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let room = try await kit.directChat(from: kit.world.bob, encrypted: false, accepted: false)
            _ = try await kit.rig.tenant.request(
                RawAdminRequest(method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.encryption/", body: ["algorithm": "m.megolm.v1.aes-sha2"]),
                as: kit.world.bob
            ).requiring(status: 200..<300, path: "encryption")
            let client = try await kit.client(.readAndSend, encrypted: .excluded)

            // Act
            let call = try await kit.callWaitingForItsEnd(
                "message_person", ["person": .string(kit.world.bob.userID.rawValue), "markdown": "Running late, start without me"], through: client)
            let report = try await kit.report(of: call, through: client)
            let bobSees = try await kit.membership(of: kit.world.alice.user.userID, in: room, as: kit.world.bob)
            let messages = try await kit.roomEvents(sentBy: kit.world.alice.user.userID, in: room, as: kit.world.bob)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "failed")
            #expect(try report.member("failure").decode(String.self, at: "code") == "first_message_withheld")
            #expect(!String(decoding: report.raw.bytes, as: UTF8.self).contains(room.rawValue))
            #expect(bobSees == "join")
            #expect(messages.isEmpty)
        }
    }

    /// With "Ask before joining conversations" on, a message to bob, whose direct invitation is pending, waits for the
    /// user before accepting it: the call answers `waiting`, one `joining` step is posted naming the chat and bob as the
    /// one who invited, its sheet shows the join and the message, and nothing reaches the server. Once the user allows
    /// it, alice joins and the message follows: the operation succeeds, `accepted_invite`, with the event bob reads as
    /// her one message.
    @Test func messagePersonAcceptingAnInvitationWaitsForTheUserWhenAskIsOn() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let room = try await kit.directChat(from: kit.world.bob, encrypted: false, accepted: false)
            let client = try await kit.client(.readAndSend, joining: .ask)
            let bob = kit.world.bob.userID
            let mark = try await kit.requestMark()

            // Act
            let call = try await client.callTool("message_person", arguments: ["person": .string(bob.rawValue), "markdown": "Hello bob", "wait_seconds": 0])
                .member("structured")
            try await kit.settle()
            let beforeAllow = try await kit.stateChangingRequests(since: mark)
            let steps = try kit.postedSteps()
            let sheets = try await kit.stepSheets()
            let rows = try await kit.stepRows()
            for step in steps {
                try await kit.answerStepAndReadItsNews(step)
            }
            try await kit.settle()
            let report = try await kit.report(of: call, through: client)
            let bobSees = try await kit.membership(of: kit.world.alice.user.userID, in: room, as: kit.world.bob)
            let messages = try await kit.roomEvents(sentBy: kit.world.alice.user.userID, in: room, as: kit.world.bob)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try call.decode(String.self, at: "state") == "waiting")
            #expect(beforeAllow.isEmpty)
            #expect(steps.count == 1)
            #expect(rows == [["conversation": room.rawValue, "invitedBy": bob.rawValue]])
            #expect(sheets.map(\.rows) == [["Conversation": room.rawValue, "Change": "Join", "Message": "message"]])
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "chat") == "accepted_invite")
            #expect(bobSees == "join")
            #expect(messages == [try report.member("outcome").decode(String.self, at: "event_id")])
        }
    }

    /// The operation's answer names the chat it acted in whatever alice's membership is now: under a grant that leaves
    /// encrypted conversations out, a message into her unencrypted chat with bob succeeds, and once she has left the chat
    /// the report still names it and the message's event, with no `hidden_by_grant`, since the grant's resolver names a
    /// room the user left and its filter hides only encrypted ones.
    @Test func messagePersonStillNamesTheChatOnceTheUserLeftIt() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let room = try await kit.directChat(from: kit.world.bob, encrypted: false, accepted: true)
            let client = try await kit.client(.readAndSend, encrypted: .excluded)
            let call = try await kit.callWaitingForItsEnd(
                "message_person", ["person": .string(kit.world.bob.userID.rawValue), "markdown": "See you tomorrow"], through: client)
            let sent = try await kit.report(of: call, through: client)

            // Act
            try await kit.atServer {
                _ = try await kit.rig.tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/leave", body: [:]), as: kit.world.alice.user)
                    .requiring(status: 200..<300, path: "leave")
            }
            let afterLeaving = try await kit.report(of: call, through: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try sent.decode(String.self, at: "state") == "succeeded")
            #expect(try afterLeaving.decode(String.self, at: "state") == "succeeded")
            #expect(try afterLeaving.member("outcome").decode(String.self, at: "chat") == "existing")
            #expect(try afterLeaving.member("outcome").decode(String.self, at: "conversation") == room.rawValue)
            #expect(try afterLeaving.member("outcome").decode(String.self, at: "event_id") == (try sent.member("outcome").decode(String.self, at: "event_id")))
            #expect((try? afterLeaving.member("outcome").decode(Bool.self, at: "hidden_by_grant")) == nil)
        }
    }
}

extension MCPScenario {
    /// The IDs of the timeline events `sender` sent in `room` (messages, encrypted or not; no state), oldest first, as
    /// `viewer` reads the room's newest 100 events at the server.
    func roomEvents(sentBy sender: UserId, in room: RoomId, as viewer: TestAccount) async throws -> [String] {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: ["dir": "b", "limit": "100"]), as: viewer
        ).requiring(status: 200..<300, path: "messages")
        return try response.document().root.member("chunk").elements().reversed().compactMap { event in
            guard (try? event.decode(String.self, at: "sender")) == sender.rawValue, (try? event.decode(String.self, at: "state_key")) == nil,
                ["m.room.message", "m.room.encrypted"].contains((try? event.decode(String.self, at: "type")) ?? "")
            else {
                return nil
            }
            return try? event.decode(String.self, at: "event_id")
        }
    }
}

extension MCPScenario {
    /// A direct chat `person` starts with alice at the server (`is_direct`, trusted private, encrypted when `encrypted`
    /// says so); when `accepted`, alice joins it and lists it in her `m.direct` as the chat with `person`. Returns once
    /// the app read the news.
    func directChat(from person: TestAccount, encrypted: Bool, accepted: Bool) async throws -> RoomId {
        let alice = world.alice.user
        var body: JSONObject = ["is_direct": true, "preset": "trusted_private_chat", "invite": [.string(alice.userID.rawValue)]]
        if encrypted {
            body["initial_state"] = [["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]]
        }
        var room: RoomId?
        try await atServer {
            let created = try await createRoom(by: person, body)
            room = created
            guard accepted else {
                return
            }
            _ = try await rig.tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(created.rawValue)", body: [:]), as: alice)
                .requiring(status: 200..<300, path: "join")
            let direct: JSONValue = .object(JSONObject(members: [JSONObject.Member(key: JSONKey(person.userID.rawValue), value: [.string(created.rawValue)])]))
            _ = try await rig.tenant.request(
                RawAdminRequest(method: .put, path: "/_matrix/client/v3/user/\(alice.userID.rawValue)/account_data/m.direct", body: direct), as: alice
            ).requiring(status: 200..<300, path: "m.direct")
        }
        guard let room else {
            throw WriteToolRunFailure.nothingSubmitted("createRoom", "no room")
        }
        return room
    }

    /// The `fab1.a.sent` notices posted so far, oldest first, by their identifiers.
    func sentNotices() throws -> [String] {
        try SharedNotificationCenter(file: rig.center).state().adds.filter { $0.request.category == .agentSent }.map { String(describing: $0.request.identifier) }
    }
}

/// What the generic tests need to call `message_person` (agent access 17.4): a message to carol, whom alice has never
/// messaged, so the call creates a chat.
extension MessagePersonToolTests: ToolCaseProvider {
    /// The message.
    static let toolCase = ToolCase("message_person", arguments: ["person": .person(.carol), "markdown": .literal("Hello from the generic case")])
}

/// `DirectChatChoices`' leak probe, half of its registration (agent access 4.10, 17.4): the chats it names when the
/// leak world asks about each of its people, so a hidden chat it named would show as a hidden room.
enum DirectChatChoicesProbe: LeakProbe, LeakProbeProvider {
    /// The probe is its own provider.
    typealias Probe = DirectChatChoicesProbe

    /// With no person to ask, it names nothing.
    static func observe(_ model: DirectChatChoices) async throws -> LeakObservation {
        try await observe(model, asking: .none)
    }

    /// The joined or invited chat it picks for each person asked.
    static func observe(_ model: DirectChatChoices, asking questions: LeakQuestions) async throws -> LeakObservation {
        var rooms: Set<RoomId> = []
        for person in questions.people {
            switch try await model.choice(with: person) {
            case .joined(let room), .invited(let room): rooms.insert(room)
            case .hidden, .none: break
            }
        }
        return LeakObservation(rooms: rooms, names: [], members: [], counts: [:])
    }
}

/// `IgnoredPeople`'s leak probe, half of its registration (agent access 4.10, 17.4): it answers only whether a person is
/// ignored, so it names no room and no member; its one count is how many of the people asked the user ignores.
enum IgnoredPeopleProbe: LeakProbe, LeakProbeProvider {
    /// The probe is its own provider.
    typealias Probe = IgnoredPeopleProbe

    /// With no person to ask, it counts none.
    static func observe(_ model: IgnoredPeople) async throws -> LeakObservation {
        try await observe(model, asking: .none)
    }

    /// How many of the people asked the user ignores.
    static func observe(_ model: IgnoredPeople, asking questions: LeakQuestions) async throws -> LeakObservation {
        var ignored: Int64 = 0
        for person in questions.people {
            if try await model.ignores(person) {
                ignored += 1
            }
        }
        return LeakObservation(rooms: [], names: [], members: [], counts: ["ignored": ignored])
    }
}
