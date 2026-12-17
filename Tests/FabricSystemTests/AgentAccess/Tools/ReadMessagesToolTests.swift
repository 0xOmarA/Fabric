import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `read_messages` (agent access 15.4) through the production composition and the shipped relay, called by the
/// official MCP Python SDK: bob's messages in the plain room as alice's store holds them, oldest first, paged back with
/// the cursor the first page gave, a cursor of one conversation refused in another, and `around` opening the context of
/// one of the conversation's messages but never reading another conversation's. Alice joined the plain room after bob
/// made it, so the room also exposes the start of its visible history.
@Suite(.scratchDirectory, .serialized)
struct ReadMessagesToolTests {
    @Test(arguments: MCPOwner.allCases)
    func aReadOnlyClientCanReachEarlierHistory(owner: MCPOwner) async throws {
        try await MCPScenario.with(owner: owner, world: [.seededHistory]) { kit in
            let client = try await kit.client(.read)
            let expected = await kit.parts.earlierMessages
            let host = kit.runningApp ?? kit.agent
            let mark = try await host.listener.logMark()
            let room = kit.world.plainRoom
            let request: JSONObject = ["conversation": .string(room.rawValue), "limit": 50]
            let answer = try await kit.callCarryingImports("read_messages", arguments: request, through: client).member("structured")
            let fills = try await host.listener.log(since: mark).filter { $0.path.hasSuffix("/messages") }
            let messages = try answer.member("messages").elements().map { try $0.decode(EventId.self, at: "id") }
            try await client.disconnect()
            await client.stop()
            #expect(!fills.isEmpty)
            #expect(fills.allSatisfy { $0.method == "GET" && $0.query["dir"] == "b" && $0.status == 200 })
            #expect(messages == expected)
        }
    }

    /// Bob writes four messages: the latest two come back oldest first with their text and sender, `older: more` and
    /// an older cursor; that cursor as `before` with a limit of one gives the second message and nothing in between is
    /// lost or repeated;
    /// the same cursor sent for another conversation is `cursor_invalid`. Around the second message, one message is
    /// that message; around a message bob wrote in the separated room, asked of the plain room, is `event_not_found`,
    /// never the separated room's message labelled as the plain room.
    @Test func readMessagesPagesBackWithoutGapsOrRepeats() async throws {
        try await MCPScenario.with { kit in
            let world = kit.world
            let bodies = (1...4).map { kit.rig.tenant.name("Message \($0)") }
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

            let page = try latest.member("messages").elements()
            #expect(try page.map { try $0.decode(EventId.self, at: "id") } == Array(sent.suffix(2)))
            #expect(try page.map { try $0.decode(String.self, at: "text") } == Array(bodies.suffix(2)))
            #expect(try page.allSatisfy { try $0.decode(UserId.self, at: "sender") == world.bob.userID })
            #expect(try latest.decode(String.self, at: "older") == "more")
            #expect(try latest.decode(String.self, at: "newer") == "latest")
            #expect(try older.member("messages").elements().map { try $0.decode(EventId.self, at: "id") } == [sent[1]])
            #expect(elsewhere == ToolCallAnswer(isError: true, leadingCode: "cursor_invalid"))
            #expect(try around.member("messages").elements().map { try $0.decode(EventId.self, at: "id") } == [sent[1]])
            #expect(foreignAround == ToolCallAnswer(isError: true, leadingCode: "event_not_found"))
        }
    }
}

/// What the generic tests need to call `read_messages` (agent access 17.4): the plain room alice shares with bob, after
/// bob writes two messages there (setup values, so AA-G17 reads the newest as a marker), read one at a time, so the
/// latest page stops at the second message beyond its limit.
/// A page that reached the gap before alice's join would ask for a fill and wait up to 4 seconds of the agent's manual
/// clock, which a generic case never moves.
extension ReadMessagesToolTests: ToolCaseProvider {
    /// The plain room's latest message.
    static let toolCase = ToolCase(
        "read_messages", arguments: ["conversation": .room(.plain), "limit": .literal(1)],
        setup: { kit, rooms in
            let room = try rooms.room(.plain)
            for number in 1...2 {
                try await kit.atServer {
                    _ = try await kit.rig.post(kit.value(of: .tenantName("Case \(number)")), to: room, as: kit.world.bob, transaction: "read-case-\(number)")
                }
            }
        })
}
