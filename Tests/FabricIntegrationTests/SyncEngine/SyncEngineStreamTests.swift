import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The acknowledging stream against tuwunel (DC 6.3 to 6.5; backbone 2.2, 2.6): the skeleton starts the stream and
/// makes the store `initialized`, incremental requests carry the stored `since`, and the store's order equals the
/// server's. The third-party oracle is tuwunel's own `/messages` order and the fault proxy's request counters.
@Suite(.scratchDirectory)
struct SyncEngineStreamTests {
    /// The skeleton makes a new store `initialized` with the stream's token; messages sent afterwards reach the store
    /// through incremental requests, every one carrying `since`, in tuwunel's order.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(3)))
    func skeletonInitializesAndIncrementalsFollowServerOrder() async throws {
        try await EngineFixture.with(suite: "w61-stream") { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Stream")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            var sent: [EventId] = []
            for index in 0..<5 {
                sent.append(try await fixture.send("message \(index)", to: room))
            }
            let last = try #require(sent.last)

            // Act
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(last, in: room, snapshot) }
            let stored = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(StoredItemsQuery.ofRoom, room.rawValue) }
            let server = try await fixture.serverOrder(of: room)
            let initial = try await fixture.initialRequests()

            // Assert
            let mainEvents = StoredOrder(rows: stored).mainEvents
            #expect(Array(server.suffix(5)) == sent.map(\.rawValue))
            #expect(Array(mainEvents.suffix(5)) == sent.map(\.rawValue))
            #expect(initial == 1)
            await owner.release()
        }
    }

    /// Fifty engines in a row over one ownership, each stopped after its first request: after the one skeleton every
    /// request carries `since`, and the stored position never goes back to awaiting a skeleton.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func fiftyRestartsAlwaysCarrySince() async throws {
        try await EngineFixture.with(suite: "w61-restarts") { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Restarts")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let before = try await fixture.continuations()

            // Act
            for index in 0..<50 {
                let event = try await fixture.send("restart \(index)", to: room)
                try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(event, in: room, snapshot) }
            }
            let after = try await fixture.continuations()
            let initial = try await fixture.initialRequests()
            let epoch = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.epoch(snapshot) }

            // Assert
            #expect(initial == 1)
            #expect(after - before >= 50)
            #expect(epoch == 1)
            await owner.release()
        }
    }
}
