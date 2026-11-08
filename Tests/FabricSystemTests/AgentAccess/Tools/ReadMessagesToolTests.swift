import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `read_messages` (agent access 15.4) through the production composition and the shipped relay, called by the
/// official MCP Python SDK: bob's messages in the plain room as alice's store holds them, oldest first, paged back with
/// the cursor the first page gave, a cursor of one conversation refused in another, and `around` opening the context of
/// one of the conversation's messages but never reading another conversation's.
@Suite(.scratchDirectory, .serialized)
struct ReadMessagesToolTests {
    /// Bob writes three messages: the latest two come back oldest first with their text and sender, `older: more` and
    /// an older cursor; that cursor as `before` gives the first message and nothing in between is lost or repeated;
    /// the same cursor sent for another conversation is `cursor_invalid`. Around the second message, one message is
    /// that message; around a message bob wrote in the separated room, asked of the plain room, is `event_not_found`,
    /// never the separated room's message labelled as the plain room.
    @Test func readMessagesPagesBackWithoutGapsOrRepeats() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let world = kit.world
            let bodies = (1...3).map { kit.rig.tenant.name("Message \($0)") }
            var sent: [EventId] = []
            for (number, body) in bodies.enumerated() {
                try await kit.atServer {
                    sent.append(try await kit.rig.post(body, to: world.plainRoom, as: world.bob, transaction: "read-\(number)"))
                }
            }
            var elsewhereEvent: EventId?
            try await kit.atServer {
                elsewhereEvent = try await kit.rig.post(kit.rig.tenant.name("Elsewhere"), to: world.separatedRoom, as: world.bob, transaction: "read-elsewhere")
            }
            let foreign = try #require(elsewhereEvent)
            let client = try await kit.client(.read)
            let plain = JSONValue.string(world.plainRoom.rawValue)

            // Act
            let latest = try await client.callTool("read_messages", arguments: ["conversation": plain, "limit": 2]).member("structured")
            let cursor = try latest.decode(String.self, at: "older_cursor")
            let older = try await client.callTool("read_messages", arguments: ["conversation": plain, "limit": 1, "before": .string(cursor)])
                .member("structured")
            let elsewhere = ToolCallAnswer(
                try await client.callTool(
                    "read_messages", arguments: ["conversation": .string(world.separatedRoom.rawValue), "before": .string(cursor)]))
            let around = try await client.callTool("read_messages", arguments: ["conversation": plain, "limit": 1, "around": .string(sent[1].rawValue)])
                .member("structured")
            let foreignAround = ToolCallAnswer(
                try await client.callTool("read_messages", arguments: ["conversation": plain, "around": .string(foreign.rawValue)]))
            try await client.disconnect()
            await client.stop()

            // Assert
            let page = try latest.member("messages").elements()
            #expect(try page.map { try $0.decode(EventId.self, at: "id") } == Array(sent.suffix(2)))
            #expect(try page.map { try $0.decode(String.self, at: "text") } == Array(bodies.suffix(2)))
            #expect(try page.allSatisfy { try $0.decode(UserId.self, at: "sender") == world.bob.userID })
            #expect(try latest.decode(String.self, at: "older") == "more")
            #expect(try latest.decode(String.self, at: "newer") == "latest")
            #expect(try older.member("messages").elements().map { try $0.decode(EventId.self, at: "id") } == [sent[0]])
            #expect(elsewhere == ToolCallAnswer(isError: true, leadingCode: "cursor_invalid"))
            #expect(try around.member("messages").elements().map { try $0.decode(EventId.self, at: "id") } == [sent[1]])
            #expect(foreignAround == ToolCallAnswer(isError: true, leadingCode: "event_not_found"))
        }
    }
}

/// What the generic tests need to call `read_messages` (agent access 17.4): the plain room alice shares with bob.
extension ReadMessagesToolTests: ToolCaseProvider {
    /// The plain room's latest messages.
    static let toolCase = ToolCase("read_messages", arguments: ["conversation": .room(.plain)])
}
