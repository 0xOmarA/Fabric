import FabricAgentAccess
import FabricCore
import FabricMCP
import FabricTestScratchTesting
import Testing

/// The change feeds `AccessServer.changes` hands each listen stream and legacy feed (agent access 3.3, 4.7): a feed is
/// held only while its stream lasts, so an agent that serves many listens over its lifetime holds only the open ones.
@Suite(.scratchDirectory)
struct ChangeFeedTests {
    /// Six feeds over two connections whose streams are released, then six whose consumers are cancelled: each is held
    /// while open, and none is held once its stream ended.
    @Test func endedListenStreamsLeaveNoHeldFeed() async throws {
        // Arrange
        let world = CommandWorld()
        let server = world.server(
            try AccessCatalog { ConfirmProbe.self }, standings: ["approved": AccessWorld.sender], facts: FixedFacts(accounts: [:], rooms: [:]))
        let interest = ChangeInterest(lists: [.tools], resources: .every)
        let elicitations = world.steps.elicitations

        // Act
        let heldWhileOpen: Int
        do {
            var released: [TrackedStream<ServerChange>] = []
            for index in 0..<6 {
                released.append(await server.changes(for: AccessWorld.peer(connection: index % 2 + 1), interest: interest))
            }
            heldWhileOpen = elicitations.heldFeedCount
            withExtendedLifetime(released) {}
        }
        let afterReleased = elicitations.heldFeedCount
        var consumers: [Task<Void, Never>] = []
        for index in 0..<6 {
            let feed = await server.changes(for: AccessWorld.peer(connection: index % 2 + 1), interest: interest)
            consumers.append(Task { for await _ in feed {} })
        }
        let heldWhileConsumed = elicitations.heldFeedCount
        for consumer in consumers {
            consumer.cancel()
            await consumer.value
        }
        let afterCancelled = elicitations.heldFeedCount

        // Assert
        #expect(heldWhileOpen == 6)
        #expect(afterReleased == 0)
        #expect(heldWhileConsumed == 6)
        #expect(afterCancelled == 0)
        await world.finish()
    }
}
