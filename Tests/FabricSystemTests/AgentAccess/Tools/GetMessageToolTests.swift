import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `get_message` (agent access 15) through the production composition and the shipped relay, called by the official
/// MCP Python SDK against tuwunel: the link `read_messages` gives a message reads back as that message with its
/// conversation, the link the search window would copy too; a text that is no link, or a link to a conversation alone,
/// is `not_a_message_link`; a link into a conversation alice is not in answers `conversation_not_found`.
@Suite(.scratchDirectory, .serialized)
struct GetMessageToolTests {
    /// Bob writes a message in the plain room: `read_messages` gives it a link, and that link through `get_message` is
    /// the same message, held on this Mac, in the plain room, with the same link; a word, a room link and a link into the
    /// separated room's ID with an event alice never saw answer as they should.
    @Test func linkFromReadMessagesReadsBackAsTheMessage() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let world = kit.world
            let body = kit.rig.tenant.name("Linked message")
            var posted: EventId?
            // Two messages, so the latest page of one stops at a message before the gap ahead of Alice's join (a page
            // that reached it would wait for a fill on the agent's manual clock, which nothing moves here).
            try await kit.atServer {
                _ = try await kit.rig.post(kit.rig.tenant.name("Earlier message"), to: world.plainRoom, as: world.bob, transaction: "link-0")
            }
            try await kit.atServer {
                posted = try await kit.rig.post(body, to: world.plainRoom, as: world.bob, transaction: "link-1")
            }
            let event = try #require(posted)
            let client = try await kit.client(.read)
            let page = try await client.callTool("read_messages", arguments: ["conversation": .string(world.plainRoom.rawValue), "limit": 1])
                .member("structured")
            let link = try #require(try page.member("messages").elements().first).decode(String.self, at: "link")

            // Act
            let read = try await client.callTool("get_message", arguments: ["link": .string(link)]).member("structured")
            let word = ToolCallAnswer(try await client.callTool("get_message", arguments: ["link": "hello"]))
            let roomOnly = ToolCallAnswer(
                try await client.callTool("get_message", arguments: ["link": .string("https://matrix.to/#/\(world.plainRoom.rawValue)")]))
            let notIn = ToolCallAnswer(
                try await client.callTool("get_message", arguments: ["link": "https://matrix.to/#/!nowhere:example.org/$nothing:example.org"]))
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try read.member("message").decode(EventId.self, at: "id") == event)
            #expect(try read.member("message").decode(String.self, at: "text") == body)
            #expect(try read.member("message").decode(String.self, at: "link") == link)
            #expect(try read.member("conversation").decode(RoomId.self, at: "id") == world.plainRoom)
            #expect(try read.decode(Bool.self, at: "held"))
            #expect(word == ToolCallAnswer(isError: true, leadingCode: "not_a_message_link"))
            #expect(roomOnly == ToolCallAnswer(isError: true, leadingCode: "not_a_message_link"))
            #expect(notIn == ToolCallAnswer(isError: true, leadingCode: "conversation_not_found"))
        }
    }
}

/// What the generic tests need to call `get_message` (agent access 17.4): a link to the plain room's latest message, as
/// Copy Link writes it.
extension GetMessageToolTests: ToolCaseProvider {
    /// The plain room's latest message, by its link.
    static let toolCase = ToolCase("get_message", arguments: ["link": .messageLink(.latestIn(.plain))])
}
