import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The window's request for a room's complete state (`RoomStateRequest`), which the sticker picker and the `:` results
/// make for a room whose packs the store may lack: a room loaded with only the skeleton's state types queues one
/// `sync.refreshRoomState`, and asking again joins it rather than queueing a second; a room whose state is complete,
/// and one the store does not hold, queue nothing.
@Suite(.scratchDirectory)
struct RoomStateRequestTests {
    /// A skeleton room.
    static let partial = try! RoomId("!partial:fabric.test")
    /// A room joined from a complete snapshot.
    static let complete = try! RoomId("!complete:fabric.test")

    /// The intent creator with the refresh registered, as the owner has it.
    static func creator(_ harness: SettingsStoreHarness) throws -> IntentCreator {
        let steps = StateSnapshotSteps(
            sender: MemoryDocumentServer(), account: harness.schema.store.account, readers: harness.readers, paths: harness.schema.store.paths,
            ingest: RoomStateIngest(account: AdminHarness.me))
        var kinds = IntentKindRegistry()
        try kinds.register(RefreshRoomStateKind(steps: steps))
        return IntentCreator(kinds: kinds)
    }

    /// A skeleton room's request queues one refresh, and a second request joins it.
    @Test func partlyLoadedRoomQueuesOneRefresh() async throws {
        // Arrange
        let harness = try await SettingsStoreHarness.make()
        try await harness.joinSkeleton(Self.partial)
        let creator = try Self.creator(harness)

        // Act
        let first = try await harness.write { txn throws(StoreFailure) in
            try RoomStateRequestHandler.queue(Self.partial, creator: creator, trace: TraceID.random(), in: &txn)
        }
        let second = try await harness.write { txn throws(StoreFailure) in
            try RoomStateRequestHandler.queue(Self.partial, creator: creator, trace: TraceID.random(), in: &txn)
        }

        // Assert
        #expect(first != nil)
        #expect(second == first)
    }

    /// A room whose state is complete, and a room the store does not hold, need nothing.
    @Test func completeOrUnknownRoomQueuesNothing() async throws {
        // Arrange
        let harness = try await SettingsStoreHarness.make()
        try await harness.join(Self.complete)
        let creator = try Self.creator(harness)

        // Act
        let complete = try await harness.write { txn throws(StoreFailure) in
            try RoomStateRequestHandler.queue(Self.complete, creator: creator, trace: TraceID.random(), in: &txn)
        }
        let unknown = try await harness.write { txn throws(StoreFailure) in
            try RoomStateRequestHandler.queue(Self.partial, creator: creator, trace: TraceID.random(), in: &txn)
        }

        // Assert
        #expect(complete == nil)
        #expect(unknown == nil)
    }
}
