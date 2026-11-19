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
    /// Bob's two messages are contiguous, and the page before the second returns the first. The agent's first sync
    /// may have left a gap before the room's start. The app fills it, and a read that still reports `loading` can be
    /// made again with the same cursor (agent access 6.4). A page reporting `more` has an older cursor to follow.
    /// In either case the program can reach the start with no extra or repeated messages. Every history fetch is
    /// the app's, since the agent no longer owns the account.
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
            let back = try await Self.page(before: cursor, in: plain, through: client, on: kit)
            let older = try back.decode(String.self, at: "older")
            let afterFill = older == "loading" ? try await Self.page(before: cursor, in: plain, through: client, on: kit) : back
            let olderAfterFill = try afterFill.decode(String.self, at: "older")
            let tail: JSONView?
            if olderAfterFill == "more" {
                let earlier = try afterFill.decode(String.self, at: "older_cursor")
                tail = try await Self.page(before: earlier, in: plain, through: client, on: kit)
            } else {
                tail = nil
            }
            let fills = try await app.listener.log(since: mark).filter { $0.method == "GET" && $0.path.hasSuffix("/messages") }
            let agentFills = try await kit.agent.listener.log(since: agentMark).filter { $0.path.hasSuffix("/messages") }
            let previousMessages = try afterFill.member("messages").elements().map { try $0.decode(EventId.self, at: "id") }
            let earlierMessages = try tail?.member("messages").elements() ?? []
            let end = try tail?.decode(String.self, at: "older") ?? olderAfterFill
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(agentFills.isEmpty)
            #expect(fills.allSatisfy { $0.query["dir"] == "b" && $0.status == 200 }, "\(fills.map { "\($0.path) \($0.query) \($0.status ?? 0)" })")
            #expect(previousMessages == [sent[0]])
            #expect(earlierMessages.isEmpty)
            #expect(end == "start_of_conversation", "History status: \(older), after waiting: \(olderAfterFill), final: \(end)")
        }
    }

    /// Reads before `cursor` while the rig delivers import and commit signals. The page has space to reach the
    /// start of this small room without stopping as soon as it has filled one visible row.
    private static func page(before cursor: String, in room: JSONValue, through client: MCPClientPeer, on kit: MCPScenario) async throws -> JSONView {
        try await client.beginCall("read_messages", arguments: ["conversation": room, "limit": 20, "before": .string(cursor)], handle: "back")
        try await kit.rig.advance(by: CommitSignalPoster.window)
        try await kit.settle()
        return try await Self.step("the page back across the take-over") { try await client.awaitCall("back").member("structured") }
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
