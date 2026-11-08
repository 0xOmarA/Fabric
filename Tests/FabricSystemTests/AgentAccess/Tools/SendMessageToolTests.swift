import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `send_message` (agent access 15.6) through the production composition, the shipped relay and the official MCP SDK:
/// the Markdown an agent sends reaches the conversation once as the composer would send it, with its reply relation and
/// with the members it names by ID mentioned, as another client reads it at the server; and a reply to an event of
/// another conversation is refused before anything is sent.
@Suite(.scratchDirectory, .serialized)
struct SendMessageToolTests {
    /// alice's client replies to bob's question in the plain room with Markdown that names bob by his full ID and @room;
    /// the operation succeeds with the event, and bob reads exactly one new message at the server: alice's, that event,
    /// bold in its formatted body, replying to his question, mentioning him alone and not the room.
    @Test func markdownReplyMentioningBobReachesBobOnce() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = kit.world.plainRoom
            let bob = kit.world.bob
            var question: EventId?
            try await kit.atServer {
                question = try await kit.rig.post("Shall we ship?", to: room, as: bob, transaction: "bob-question")
            }
            let asked = try #require(question)
            let before = try await kit.rig.messages(in: room, as: bob)
            let markdown = "**Yes**, \(bob.userID.rawValue): ship it. @room"

            // Act
            let call = try await kit.callReadingItsNews(
                "send_message", ["conversation": .string(room.rawValue), "markdown": .string(markdown), "reply_to": .string(asked.rawValue)], through: client)
            let report = try await kit.report(of: call, through: client)
            let after = try await kit.rig.messages(in: room, as: bob)
            let sent = try report.member("outcome").decode(String.self, at: "event_id")
            let content = try await kit.eventContent(sent, in: room, as: bob)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "conversation") == room.rawValue)
            #expect(after.map(\.event) == before.map(\.event) + [sent])
            #expect(after.last?.sender == kit.world.alice.user.userID.rawValue)
            #expect(try content.decode(String.self, at: "formatted_body").contains("<strong>Yes</strong>"))
            #expect(try content.member("m.relates_to").member("m.in_reply_to").decode(String.self, at: "event_id") == asked.rawValue)
            #expect(try content.member("m.mentions").decode([String].self, at: "user_ids") == [bob.userID.rawValue])
            #expect((try? content.member("m.mentions").decode(Bool.self, at: "room")) == nil)
        }
    }

    /// A message into the encrypted direct chat bob started with alice reaches the server encrypted: bob reads one new
    /// event of alice's there, the operation's event, an `m.room.encrypted` event under Megolm whose content holds no
    /// plaintext, and the raw event carries none of the words sent.
    @Test func messageToAnEncryptedConversationReachesTheServerEncrypted() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let room = try await kit.directChat(from: kit.world.bob, encrypted: true, accepted: true)
            let client = try await kit.client(.readAndSend)
            let words = "Quarterly figures attached"

            // Act
            let call = try await kit.callReadingItsNews("send_message", ["conversation": .string(room.rawValue), "markdown": .string(words)], through: client)
            let report = try await kit.report(of: call, through: client)
            let sent = try report.member("outcome").decode(String.self, at: "event_id")
            let events = try await kit.roomEvents(sentBy: kit.world.alice.user.userID, in: room, as: kit.world.bob)
            let event = try await kit.serverEvent(sent, in: room, as: kit.world.bob)
            let raw = String(decoding: try event.value().encoded(), as: UTF8.self)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(events == [sent])
            #expect(try event.decode(String.self, at: "type") == "m.room.encrypted")
            #expect(try event.member("content").decode(String.self, at: "algorithm") == "m.megolm.v1.aes-sha2")
            #expect((try? event.member("content").decode(String.self, at: "body")) == nil)
            #expect(!raw.contains(words))
        }
    }

    /// A message into the plain room whose call leaves `wait_seconds` out waits for its operation's end (10 seconds at
    /// most) and returns `succeeded` with its event, and the agent posts its send notice ("Notify me when it sends" is on
    /// by default), with each host as the owner. With the app as owner the agent learns of the app's commits from the
    /// app's commit signals, which the rig carries once its clocks move (`callWaitingForItsEnd`).
    @Test(arguments: MCPOwner.allCases)
    func waitingSendSucceedsAndPostsItsNoticeUnderEitherOwner(owner: MCPOwner) async throws {
        try await MCPScenario.with(owner: owner) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = kit.world.plainRoom

            // Act
            let report = try await kit.callWaitingForItsEnd("send_message", ["conversation": .string(room.rawValue), "markdown": "Waiting for the end"], through: client)
            try await kit.settle()
            let notices = try kit.sentNotices()
            let messages = try await kit.rig.messages(in: room, as: kit.world.bob)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try messages.last?.event == report.member("outcome").decode(String.self, at: "event_id"))
            #expect(notices.count == 1)
        }
    }

    /// A reply to an event of another conversation (the separated room's latest) is `event_not_found`, and alice's
    /// hosts send nothing.
    @Test func replyToAnEventOfAnotherConversationIsRefused() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            var elsewhere: EventId?
            try await kit.atServer {
                elsewhere = try await kit.rig.post("Elsewhere", to: kit.world.separatedRoom, as: kit.world.bob, transaction: "bob-elsewhere")
            }
            let other = try #require(elsewhere)
            let mark = try await kit.requestMark()

            // Act
            let answer = try await client.callTool(
                "send_message",
                arguments: [
                    "conversation": .string(kit.world.plainRoom.rawValue), "markdown": "Hello", "reply_to": .string(other.rawValue), "wait_seconds": 0,
                ])
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(ToolCallAnswer(answer) == ToolCallAnswer(isError: true, leadingCode: "event_not_found"))
            #expect(requests.isEmpty)
        }
    }

    /// bob starts a thread in the plain room: a message with `thread_root` and `style: notice` lands in the thread as
    /// `m.notice`, and one with that `thread_root` and `reply_to` the first, `style: emote`, lands in the thread as a
    /// reply to it, `m.emote`, as bob reads both at the server.
    @Test func threadReplyLandsInTheThreadWithItsStyle() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = kit.world.plainRoom
            var root: EventId?
            try await kit.atServer {
                root = try await kit.rig.post("Thread root", to: room, as: kit.world.bob, transaction: "bob-root")
            }
            let thread = try #require(root)

            // Act
            let noticeCall = try await kit.callReadingItsNews(
                "send_message", ["conversation": .string(room.rawValue), "markdown": "In the thread", "thread_root": .string(thread.rawValue), "style": "notice"],
                through: client)
            let notice = try await kit.report(of: noticeCall, through: client).member("outcome").decode(String.self, at: "event_id")
            let emoteCall = try await kit.callReadingItsNews(
                "send_message",
                [
                    "conversation": .string(room.rawValue), "markdown": "waves", "thread_root": .string(thread.rawValue), "reply_to": .string(notice),
                    "style": "emote",
                ],
                through: client)
            let emote = try await kit.report(of: emoteCall, through: client).member("outcome").decode(String.self, at: "event_id")
            let noticeContent = try await kit.eventContent(notice, in: room, as: kit.world.bob)
            let emoteContent = try await kit.eventContent(emote, in: room, as: kit.world.bob)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try noticeContent.decode(String.self, at: "msgtype") == "m.notice")
            #expect(try noticeContent.member("m.relates_to").decode(String.self, at: "rel_type") == "m.thread")
            #expect(try noticeContent.member("m.relates_to").decode(String.self, at: "event_id") == thread.rawValue)
            #expect(try emoteContent.decode(String.self, at: "msgtype") == "m.emote")
            #expect(try emoteContent.member("m.relates_to").decode(String.self, at: "rel_type") == "m.thread")
            #expect(try emoteContent.member("m.relates_to").decode(String.self, at: "event_id") == thread.rawValue)
            #expect(try emoteContent.member("m.relates_to").member("m.in_reply_to").decode(String.self, at: "event_id") == notice)
            #expect((try? emoteContent.member("m.relates_to").decode(Bool.self, at: "is_falling_back")) != true)
        }
    }

    /// A conversation a tombstone replaced is `not_permitted_in_conversation` with the fact `room:replaced`, and text
    /// that shows nothing once its Markdown is read is `invalid_argument`; alice's hosts send nothing for either.
    @Test func sendToAReplacedRoomOrOfNothingIsRefused() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let replaced = try kit.scratchRoom()
            let successor = try kit.scratchRoom()
            try await kit.atServer {
                _ = try await kit.rig.tenant.request(
                    RawAdminRequest(
                        method: .put, path: "/_matrix/client/v3/rooms/\(replaced.rawValue)/state/m.room.tombstone/",
                        body: ["body": "This conversation moved.", "replacement_room": .string(successor.rawValue)]),
                    as: kit.world.alice.user
                ).requiring(status: 200..<300, path: "tombstone")
            }
            let mark = try await kit.requestMark()

            // Act
            let toReplaced = try await client.callTool(
                "send_message", arguments: ["conversation": .string(replaced.rawValue), "markdown": "Hello", "wait_seconds": 0])
            let ofNothing = try await client.callTool(
                "send_message", arguments: ["conversation": .string(kit.world.plainRoom.rawValue), "markdown": "   ", "wait_seconds": 0])
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(ToolCallRefusal(toReplaced) == ToolCallRefusal(code: "not_permitted_in_conversation", fact: "room:replaced"))
            #expect(ToolCallAnswer(ofNothing) == ToolCallAnswer(isError: true, leadingCode: "invalid_argument"))
            #expect(requests.isEmpty)
        }
    }
}

/// What the generic tests need to call `send_message` (agent access 17.4): a short message into a scratch room, whose
/// effect is one new message there.
extension SendMessageToolTests: ToolCaseProvider {
    /// The message.
    static let toolCase = ToolCase(
        "send_message", arguments: ["conversation": .room(.scratch), "markdown": .literal("Hello from the generic case")], effect: .message(in: .scratch))
}
