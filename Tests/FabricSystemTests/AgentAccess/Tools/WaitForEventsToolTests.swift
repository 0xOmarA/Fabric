import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `wait_for_events` (agent access 15.5) through the production composition and the shipped relay, called by the
/// official MCP Python SDK: a cursor taken with `timeout_seconds: 0`, then bob's message in the plain room returned once
/// as a `message` event with its preview, and a filter on another conversation returning nothing.
@Suite(.scratchDirectory, .serialized)
struct WaitForEventsToolTests {
    /// With a cursor taken before bob writes, a wait after it returns bob's message once as a `message` event of the
    /// plain room with the start of its text; the same wait narrowed to the separated room returns no event and times
    /// out at once; a wait after the new cursor returns nothing again.
    @Test func waitForEventsReturnsANewMessageOnceAndHonoursTheConversationFilter() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let world = kit.world
            let client = try await kit.client(.read)
            let start = try await client.callTool("wait_for_events", arguments: ["timeout_seconds": 0]).member("structured")
            let cursor = try start.decode(String.self, at: "cursor")
            let body = kit.rig.tenant.name("Wake up")
            var sent: EventId?
            try await kit.atServer {
                sent = try await kit.rig.post(body, to: world.plainRoom, as: world.bob, transaction: "wait-1")
            }

            // Act
            let woken = try await client.callTool("wait_for_events", arguments: ["after": .string(cursor), "timeout_seconds": 0]).member("structured")
            let narrowed = try await client.callTool(
                "wait_for_events",
                arguments: ["after": .string(cursor), "timeout_seconds": 0, "conversations": [.string(world.separatedRoom.rawValue)]]
            ).member("structured")
            let again = try await client.callTool(
                "wait_for_events", arguments: ["after": .string(try woken.decode(String.self, at: "cursor")), "timeout_seconds": 0]
            ).member("structured")
            try await client.disconnect()
            await client.stop()

            // Assert
            let events = try woken.member("events").elements()
            #expect(events.count == 1)
            let event = try #require(events.first)
            #expect(try event.decode(String.self, at: "kind") == "message")
            #expect(try event.member("conversation").decode(RoomId.self, at: "id") == world.plainRoom)
            #expect(try event.decode(EventId.self, at: "event_id") == sent)
            #expect(try event.member("sender").decode(UserId.self, at: "id") == world.bob.userID)
            #expect(try event.member("message").decode(String.self, at: "text_preview") == body)
            #expect(try woken.decode(String.self, at: "outcome") == "events")
            #expect(try narrowed.member("events").elements().isEmpty)
            #expect(try narrowed.decode(String.self, at: "outcome") == "timeout")
            #expect(try again.member("events").elements().isEmpty)
        }
    }

    /// A limited sync in the muted room (the gap trigger, 17.6; 8.2's gap rows and the journal's own gap work): a wait
    /// after a cursor taken before it returns one `messages_missing` naming the muted room, ahead of the message the
    /// limited sync left behind its gap, and, once the gap work filled it, each of bob's 22 messages exactly once as a
    /// `message` of that room. No other conversation is named. The waits answer at once (`timeout_seconds: 0`) and are
    /// repeated at most five times, a settle apart, so a gap that is never filled fails instead of hanging.
    @Test func mutedRoomGapReturnsMessagesMissingThenTheMessages() async throws {
        try await MCPScenario.with(world: [.mutedRoom]) { kit in
            // Arrange
            let client = try await kit.client(.read)
            var cursor = try await kit.eventCursor(through: client)

            // Act
            let gap = try await kit.fireGap()
            var events: [JSONView] = []
            for _ in 0..<5 {
                let answer = try await client.callTool("wait_for_events", arguments: ["after": .string(cursor), "timeout_seconds": 0]).member("structured")
                events += try answer.member("events").elements()
                cursor = try answer.decode(String.self, at: "cursor")
                let placed = Set(events.compactMap { try? $0.decode(EventId.self, at: "event_id") })
                if gap.sent.allSatisfy(placed.contains) {
                    break
                }
                try await kit.counterpartActed()
            }
            try await client.disconnect()
            await client.stop()

            // Assert
            let kinds = try events.map { try $0.decode(String.self, at: "kind") }
            let rooms = try events.map { try $0.member("conversation").decode(RoomId.self, at: "id") }
            let missing = kinds.indices.filter { kinds[$0] == GapTrigger.kind }
            let messages = try events.filter { try $0.decode(String.self, at: "kind") == "message" }.map { try $0.decode(EventId.self, at: "event_id") }
            let behind = try #require(gap.behindTheGap.first)
            #expect(gap.behindTheGap.count == 1)
            #expect(missing.count == 1)
            #expect(missing.map { rooms[$0] } == [gap.room])
            #expect(messages.sorted { $0.rawValue < $1.rawValue } == gap.sent.sorted { $0.rawValue < $1.rawValue })
            #expect(Set(rooms) == [gap.room])
            let behindAt = try events.firstIndex { try $0.decode(String.self, at: "event_id") == behind.rawValue }
            #expect(missing.first.map { first in behindAt.map { first < $0 } ?? false } == true)
        }
    }
}

/// What the generic tests need to call `wait_for_events` (agent access 17.4): a wait that answers at once, so no case
/// holds a call open for the default 50 seconds, after a cursor the caller took before bob's message, so the wait
/// returns that message as an event (AA-G17 reads its preview); a body that binds without its caller waits from now.
extension WaitForEventsToolTests: ToolCaseProvider {
    /// Bob's message in the plain room, the setup's text, waited for after a cursor taken before it, answered at once.
    static let toolCase = ToolCase(
        "wait_for_events", arguments: ["after": .eventCursorBeforeSetup, "timeout_seconds": .literal(0)],
        setup: { kit, _ in
            try await kit.atServer {
                _ = try await kit.rig.post(kit.value(of: .tenantName("Wait case")), to: kit.world.plainRoom, as: kit.world.bob, transaction: "wait-case")
            }
        })
}
