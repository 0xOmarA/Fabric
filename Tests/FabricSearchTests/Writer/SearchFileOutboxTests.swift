import FabricCore
import FabricSQLite
@testable import FabricSearch
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// The outbox between the account store and the search file (search engine options 4.4; the review of the sealed
/// pages, findings 5, 6 and 9): what the store committed reaches the search file once, a search-file commit that fails
/// loses nothing, a file that holds less than the store saw is rebuilt, and a change of the file's generation keeps
/// every row written after its snapshot.
@Suite(.scratchDirectory)
struct SearchFileOutboxTests {
    /// The room.
    static let room = TestIDs.room("outbox")

    /// The search file's write fails on a full disk at its first WAL write: the store's commit stands, its outbox row
    /// stays, nothing reaches the search file, and the next drain once space is back writes the message exactly once.
    /// Fails if a failed search commit is taken as applied (the row deleted, the message lost) or if the drain redoes
    /// from memory what the store does not hold.
    @Test func fullDiskOnTheSearchFileLosesNothing() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let reopened = try await Self.reopenWithFaults(harness)
        let world = try #require(reopened.searchWorld)
        let message = TestEvent.text("full-disk", "storage pressure", at: 1_700_000_000_000)
        try await reopened.store.store([message], in: Self.room)
        world.arm([SQLiteFaultRule(at: try reopened.nextSearchOrdinal(), .fullUntilReleased)])

        // Act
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

        // Assert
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
        // Arrange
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

        // Act
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(filePath: file.path(percentEncoded: false) + suffix))
        }
        try FileManager.default.copyItem(at: copy, to: file)
        let restored = try await SearchFileHarness.open(root: root)

        // Assert
        #expect(unchangedVerdict == .consistent)
        #expect(restored.recovery.verdict == .rebuild(.fileBehindStore))
        await restored.close()
    }

    /// A change of the file's generation: the new file is built from the old at the snapshot, messages keep arriving
    /// and are written into the old file meanwhile, and the next commits would delete their outbox rows; once the new
    /// file replaces the old, it holds every message, those after the snapshot redone from the kept rows. Fails if the
    /// rows after the snapshot are deleted before the new generation is in place (the deliberate mistake: the retention
    /// ignored).
    @Test func generationChangeKeepsTheRowsAfterItsSnapshot() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let before = TestEvent.text("before", "written before the snapshot", at: 1_700_000_000_000)
        let during = [
            TestEvent.text("during-1", "arrived while copying", at: 1_700_000_001_000),
            TestEvent.text("during-2", "arrived later still", at: 1_700_000_002_000),
        ]
        try await harness.receive([before], in: Self.room)
        let snapshot = try await harness.live.beginGenerationChange()
        let next = try await Self.copy(harness, at: snapshot, named: "next.sqlite")
        for message in during {
            try await harness.receive([message], in: Self.room)
        }
        try await harness.store.store([TestEvent.text("unrelated", "commit after the copy", at: 1_700_000_003_000)], in: Self.room)

        // Act
        let redo = try await harness.live.finishGenerationChange(next)
        try await harness.store.store([TestEvent.text("after", "after the swap", at: 1_700_000_004_000)], in: Self.room)
        try await harness.drain()

        // Assert
        let texts = try await next.read { txn throws(StoreFailure) in try txn.query(SearchFileProbe.records, NoBindings()) }.map(\.text)
        #expect(texts == ["written before the snapshot", "arrived while copying", "arrived later still", "commit after the copy", "after the swap"])
        #expect(redo.redone >= 3)
        #expect(redo.written == 3)
        await harness.close()
        await next.close()
    }

    /// The store's copy of the search file's applied commit (`SearchStateKey.appliedCommit`, which the store author's
    /// eviction rule reads) follows only what a checkpoint made durable in the search file: after a drain it stays
    /// where it was, after the checkpoint the next store transaction raises it to the drained commit. Fails if the store
    /// mirrors a commit the search file may still lose to a power cut (the deliberate mistake: the applied commit
    /// instead of the checkpointed one), which a cut would turn into a rebuild.
    @Test func storeMirrorsOnlyWhatACheckpointMadeDurable() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        try await harness.store.store([TestEvent.text("durable-1", "first", at: 1_700_000_000_000)], in: Self.room)
        try await harness.live.drain()
        let drained = try await harness.appliedCommit()

        // Act
        try await harness.store.store([TestEvent.text("durable-2", "second", at: 1_700_000_001_000)], in: Self.room)
        let beforeCheckpoint = try await Self.storeCopy(harness)
        _ = await harness.file.checkpointNow()
        try await harness.store.store([TestEvent.text("durable-3", "third", at: 1_700_000_002_000)], in: Self.room)
        let afterCheckpoint = try await Self.storeCopy(harness)

        // Assert
        #expect(drained > 0)
        #expect((beforeCheckpoint ?? 0) < drained)
        #expect(afterCheckpoint == drained)
        await harness.close()
    }

    /// The store's `search_state.appliedCommit`, if written.
    static func storeCopy(_ harness: SearchFileHarness) async throws -> Int64? {
        try await harness.store.read { txn throws(StoreFailure) in
            try txn.query(StoreStateProbe.value, SearchStateKey.appliedCommit.rawValue).first
        }
    }

    /// The harness's store and search file opened again with a fault world over the search file's folder.
    static func reopenWithFaults(_ harness: SearchFileHarness) async throws -> SearchFileHarness {
        let root = harness.store.root
        await harness.close()
        return try await SearchFileHarness.open(root: root, faults: true)
    }

    /// A new generation's file built beside the current one from its records, holding every change up to `snapshot`:
    /// what the file layer's copy produces.
    static func copy(_ harness: SearchFileHarness, at snapshot: Int64, named name: String) async throws -> SharedDatabase {
        let records = try await harness.records()
        let analyzer = harness.analyzer
        var changes = SearchFileChangeSet()
        try changes.upsert(
            try records.map { stored in
                let record = SearchRecord(
                    key: SearchDocKey(rawValue: stored.key), event: try EventId(stored.event), room: try RoomId(stored.room),
                    sender: try UserId(stored.sender), threadRoot: try stored.threadRoot.map { try EventId($0) }, kinds: stored.kinds,
                    contentVersion: stored.version, text: UserText(stored.text))
                return AnalyzedRecord(record: record, tokens: analyzer.document(record.text), revision: analyzer.revision)
            })
        let next = try await SharedDatabase.open(
            harness.fileURL.deletingLastPathComponent().appending(path: name), kind: .uiState,
            modules: try SchemaModuleSet([StandInSearchFileModule.self]), profile: ConnectionProfile(.app),
            checkpoints: SearchFileHarness.everyCommit, checkpointObserver: harness.progress
        ).database
        let writer = SearchFileWriter(encoding: HexTokenEncoding(), analyzer: analyzer)
        let set = changes
        try await next.write { txn throws(StoreFailure) in
            _ = try writer.apply(set, in: &txn)
            try writer.markApplied(snapshot, in: &txn)
        }
        return next
    }
}

/// One `search_state` value of the account store.
enum StoreStateProbe: StoreQuery {
    /// By key.
    case value

    /// The key.
    typealias Bindings = String
    /// The value.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT value FROM search_state WHERE key = ?" }
    /// The search module.
    var module: SchemaModuleID { .search }
}
