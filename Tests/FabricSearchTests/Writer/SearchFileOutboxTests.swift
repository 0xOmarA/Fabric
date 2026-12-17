import FabricCore
import FabricSQLite
@testable import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The outbox between the account store and the search file (search engine options 4.4; the review of the sealed
/// pages, findings 5, 6 and 9): what the store committed reaches the search file once, a search-file commit that fails
/// loses nothing, a file that holds less than the store saw is rebuilt, and a change of the file's generation keeps
/// every row written after its snapshot.
@Suite(.scratchDirectory)
struct SearchFileOutboxTests {
    static let room = TestIDs.room("outbox")

    /// The search file's write fails on a full disk at its first WAL write: the store's commit stands, its outbox row
    /// stays, nothing reaches the search file, and the next drain once space is back writes the message exactly once.
    /// Fails if a failed search commit is taken as applied (the row deleted, the message lost) or if the drain redoes
    /// from memory what the store does not hold.
    @Test func fullDiskOnTheSearchFileLosesNothing() async throws {
        let harness = try await SearchFileHarness.make()
        let reopened = try await Self.reopenWithFaults(harness)
        let world = try #require(reopened.searchWorld)
        let message = TestEvent.text("full-disk", "storage pressure", at: 1_700_000_000_000)
        try await reopened.store.store([message], in: Self.room)
        world.arm([SQLiteFaultRule(at: try reopened.nextSearchOrdinal(), .fullUntilReleased)])

        var failure: StoreFailure?
        do {
            try await reopened.drain()
        } catch let error as StoreFailure {
            failure = error
        }
        let outboxAfterFailure = try await reopened.outbox()
        let recordsAfterFailure = try await reopened.records()
        world.releaseFull()
        try await reopened.store.store([TestEvent.text("after", "space returned", at: 1_700_000_001_000)], in: Self.room)
        let counts = try await reopened.drain()

        #expect(failure == .diskFull)
        #expect(outboxAfterFailure.count == 1)
        #expect(recordsAfterFailure.isEmpty)
        #expect(try await reopened.store.read { txn throws(StoreFailure) in try txn.lookup(message.id) } != .notInterned)
        #expect(counts.written == 2)
        #expect(try await reopened.records().map(\.text) == ["storage pressure", "space returned"])
        await reopened.close()
    }

    /// A search file put back from an older copy holds less than the store saw it hold: the open says it must be
    /// rebuilt, while the unchanged file opens as consistent. Fails if the store keeps no copy of the applied commit
    /// (the deliberate mistake: the stage does not raise it) and the outbox alone decides.
    @Test func fileBehindTheStoreMustBeRebuilt() async throws {
        let harness = try await SearchFileHarness.make()
        let root = harness.store.root
        try await harness.receive([TestEvent.text("one", "first", at: 1_700_000_000_000)], in: Self.room)
        let file = harness.fileURL
        await harness.close()
        let copy = root.appending(path: "older-search.sqlite")
        try FileManager.default.copyItem(at: file, to: copy)
        let second = try await SearchFileHarness.open(root: root)
        try await second.receive([TestEvent.text("two", "second", at: 1_700_000_001_000)], in: Self.room)
        try await second.receive([TestEvent.text("three", "third", at: 1_700_000_002_000)], in: Self.room)
        await second.close()
        let unchanged = try await SearchFileHarness.open(root: root)
        let unchangedVerdict = unchanged.recovery.verdict
        await unchanged.close()

        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(filePath: file.path(percentEncoded: false) + suffix))
        }
        try FileManager.default.copyItem(at: copy, to: file)
        let restored = try await SearchFileHarness.open(root: root)

        #expect(unchangedVerdict == .consistent)
        #expect(restored.recovery.verdict == .rebuild(.fileBehindStore))
        await restored.close()
    }

    /// The store's copy of the search file's applied commit (`SearchStateKey.appliedCommit`, which the store author's
    /// eviction rule reads) follows only what a checkpoint made durable in the search file: after a drain it stays
    /// where it was, after the checkpoint the next store transaction raises it to the drained commit. Fails if the store
    /// mirrors a commit the search file may still lose to a power cut (the deliberate mistake: the applied commit
    /// instead of the checkpointed one), which a cut would turn into a rebuild.
    @Test func storeMirrorsOnlyWhatACheckpointMadeDurable() async throws {
        let harness = try await SearchFileHarness.make()
        try await harness.store.store([TestEvent.text("durable-1", "first", at: 1_700_000_000_000)], in: Self.room)
        try await harness.live.drain()
        let drained = try await harness.appliedCommit()

        try await harness.store.store([TestEvent.text("durable-2", "second", at: 1_700_000_001_000)], in: Self.room)
        let beforeCheckpoint = try await Self.storeCopy(harness)
        _ = await harness.file.checkpointNow()
        try await harness.store.store([TestEvent.text("durable-3", "third", at: 1_700_000_002_000)], in: Self.room)
        let afterCheckpoint = try await Self.storeCopy(harness)

        #expect(drained > 0)
        #expect((beforeCheckpoint ?? 0) < drained)
        #expect(afterCheckpoint == drained)
        await harness.close()
    }

    /// The store's `search_state.appliedCommit`, if written.
    static func storeCopy(_ harness: SearchFileHarness) async throws -> Int64? {
        try await harness.store.read { txn throws(StoreFailure) in
            try txn.query(storeStateProbe, SearchStateKey.appliedCommit.rawValue).first
        }
    }

    /// The harness's store and search file opened again with a fault world over the search file's folder.
    static func reopenWithFaults(_ harness: SearchFileHarness) async throws -> SearchFileHarness {
        let root = harness.store.root
        await harness.close()
        return try await SearchFileHarness.open(root: root, faults: true)
    }

}

/// One `search_state` value of the account store.
/// Binds the key.
let storeStateProbe: some StoreQuery<String, Int64> = SearchModule.query("SELECT value FROM search_state WHERE key = ?")
