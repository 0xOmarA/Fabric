import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `message_person` (agent access 15.8) through the production composition, the shipped relay and the official MCP SDK:
/// a message to carol, whom alice has never messaged, creates one direct chat with the message as its first message,
/// which carol finds at the server; a second message to her reuses that chat; and messaging oneself is refused.
@Suite(.scratchDirectory, .serialized)
struct MessagePersonToolTests {
    /// The first call creates one chat with carol and sends its message once (`created`, with the event); carol is
    /// invited to it as a direct chat and, once she joins, reads alice's one message there. The second call goes into the
    /// same chat (`existing`), and carol then reads both messages, the first one still once.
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
            try await client.disconnect()
            await client.stop()

            // Assert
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

/// What the generic tests need to call `message_person` (agent access 17.4): a message to carol, whom alice has never
/// messaged, so the call creates a chat.
extension MessagePersonToolTests: ToolCaseProvider {
    /// The message.
    static let toolCase = ToolCase("message_person", arguments: ["person": .person(.carol), "markdown": .literal("Hello from the generic case")])
}
