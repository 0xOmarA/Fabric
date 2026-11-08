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
}

/// What the generic tests need to call `send_message` (agent access 17.4): a short message into a scratch room, whose
/// effect is one new message there.
extension SendMessageToolTests: ToolCaseProvider {
    /// The message.
    static let toolCase = ToolCase(
        "send_message", arguments: ["conversation": .room(.scratch), "markdown": .literal("Hello from the generic case")], effect: .message(in: .scratch))
}
