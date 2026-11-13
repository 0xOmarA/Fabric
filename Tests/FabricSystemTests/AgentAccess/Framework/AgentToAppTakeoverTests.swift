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
