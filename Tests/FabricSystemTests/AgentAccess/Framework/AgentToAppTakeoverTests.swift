import FabricCore
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// The account moves from the agent to the app while a client stays connected to the agent host (the person opens the
/// app while an agent app works; backbone 3.3, agent access 11): through the production composition, the shipped relay
/// and the official MCP Python SDK, bob's message before the hand-over is read through the agent host as the owner, his
/// message after it through the same host observing the app's commits, on one connection. Each read is the latest
/// message alone: a page that reaches a gap (the one before alice's join, or one the app's first sync after taking over
/// may leave between the two messages) asks for a fill and waits for it on the rig's manual clock, which nothing moves
/// during a call.
@Suite(.scratchDirectory, .serialized)
struct AgentToAppTakeoverTests {
    /// The agent owns alice's account and a client reads bob's first message; the app is opened and takes the account
    /// over (`MCPScenario.takeOverWithApp()`); bob writes again, the app's commit reaches the observing agent once the
    /// commit signal's window has passed, and the same connection reads his second message as the latest.
    @Test func aConnectedClientReadsOnAcrossTheAppTakingTheAccountOver() async throws {
        try await MCPScenario.with(owner: .agent) { kit in
            // Arrange
            let world = kit.world
            let plain = JSONValue.string(world.plainRoom.rawValue)
            var sent: [EventId] = []
            try await kit.atServer {
                sent.append(try await kit.rig.post(kit.rig.tenant.name("Before"), to: world.plainRoom, as: world.bob, transaction: "takeover-0"))
            }
            let client = try await kit.client(.read)
            let before = try await Self.step("the first read, the agent owning") { try await client.callTool("read_messages", arguments: ["conversation": plain, "limit": 1]).member("structured") }
            let agentOwnedBefore = kit.agent.ownership(of: world.alice.key).last?.state == "owning"

            // Act
            try await Self.step("the app's take-over") { try await kit.takeOverWithApp() }
            try await kit.atServer {
                sent.append(try await kit.rig.post(kit.rig.tenant.name("After"), to: world.plainRoom, as: world.bob, transaction: "takeover-1"))
            }
            try await kit.rig.advance(by: CommitSignalPoster.window)
            try await kit.settle()
            let after = try await Self.step("the read of the latest message, the app owning") {
                try await client.callTool("read_messages", arguments: ["conversation": plain, "limit": 1]).member("structured")
            }
            let app = try #require(kit.runningApp)
            let appOwns = app.ownership(of: world.alice.key).last?.state == "owning"
            let agentOwnsAfter = kit.agent.ownership(of: world.alice.key).last?.state == "owning"
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(agentOwnedBefore)
            #expect(try before.member("messages").elements().map { try $0.decode(EventId.self, at: "id") } == [sent[0]])
            #expect(appOwns)
            #expect(!agentOwnsAfter)
            #expect(try after.member("messages").elements().map { try $0.decode(EventId.self, at: "id") } == [sent[1]])
        }
    }

    /// A page back across the hand-over is answered by the app's store and, where history is missing, filled by the app:
    /// bob's two messages are contiguous, and the page before the second walks over the first and the room's state.
    /// Whether a gap lies there depends on how the agent's first sync met the room's set-up (2026-11-15): when that sync
    /// reached the room's creation the store starts at the room start and the page needs no fill; otherwise it meets
    /// the gap the sync left, `read_messages` asks the owner, the app now, to fill it (agent access 6.4), and the app
    /// fetches the history (`/messages` backwards, a page or more) well inside the read's 4 second wait, which the rig's
    /// clock never reaches here. Either way the page answers bob's earlier message and the start of the conversation:
    /// a gap met and never filled answers `loading` instead. Every fill is the app's, never the agent's, which no longer
    /// owns the account; a page holding the creation ends history even with an `end`
    /// (`TimelineMergeTests.backwardPageHoldingTheRoomsCreationEndsHistoryDespiteItsEndToken`).
    @Test func aPageBackAcrossTheTakeOverIsFilledByTheAppAndAnswers() async throws {
        try await MCPScenario.with(owner: .agent) { kit in
            // Arrange
            let world = kit.world
            let plain = JSONValue.string(world.plainRoom.rawValue)
            var sent: [EventId] = []
            try await kit.atServer {
                sent.append(try await kit.rig.post(kit.rig.tenant.name("Before"), to: world.plainRoom, as: world.bob, transaction: "gap-0"))
            }
            let client = try await kit.client(.read)
            try await kit.takeOverWithApp()
            try await kit.atServer {
                sent.append(try await kit.rig.post(kit.rig.tenant.name("After"), to: world.plainRoom, as: world.bob, transaction: "gap-1"))
            }
            try await kit.rig.advance(by: CommitSignalPoster.window)
            try await kit.settle()
            let latest = try await client.callTool("read_messages", arguments: ["conversation": plain, "limit": 1]).member("structured")
            let cursor = try latest.decode(String.self, at: "older_cursor")
            let app = try #require(kit.runningApp)
            let mark = try await app.listener.logMark()
            let agentMark = try await kit.agent.listener.logMark()

            // Act
            try await client.beginCall("read_messages", arguments: ["conversation": plain, "limit": 1, "before": .string(cursor)], handle: "back")
            try await kit.rig.advance(by: CommitSignalPoster.window)
            try await kit.settle()
            let fills = try await app.listener.log(since: mark).filter { $0.method == "GET" && $0.path.hasSuffix("/messages") }
            let agentFills = try await kit.agent.listener.log(since: agentMark).filter { $0.path.hasSuffix("/messages") }
            let back = try await Self.step("the page back across the take-over") { try await client.awaitCall("back").member("structured") }
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(agentFills.isEmpty)
            #expect(fills.allSatisfy { $0.query["dir"] == "b" && $0.status == 200 }, "\(fills.map { "\($0.path) \($0.query) \($0.status ?? 0)" })")
            #expect(try back.member("messages").elements().map { try $0.decode(EventId.self, at: "id") } == [sent[0]])
            #expect(try back.decode(String.self, at: "older") == "start_of_conversation")
        }
    }

    /// The value of `body`, a failure of it recorded with the step's `name` first, so a timed-out call says which it was.
    private static func step<Value>(
        _ name: String, isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> Value
    ) async throws -> Value {
        do {
            return try await body()
        } catch {
            Issue.record("\(name) failed: \(error)")
            throw error
        }
    }
}
