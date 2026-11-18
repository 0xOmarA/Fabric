import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The background checkpointer and an attached search file (search engine options 4.1; DC 2.8.6, 2.8.11): the WAL hook
/// says which database committed, a `search` log over the threshold gets a pass of its own through a checkpoint
/// connection that attaches the file, and the search file's frames never schedule a pass of the store's file.
@Suite(.scratchDirectory)
struct SearchCheckpointTests {
    /// The two files of one test.
    private struct Files {
        /// The store's file.
        let store: URL
        /// The search file.
        let search: URL
    }

    /// A store file and a search file in a fresh folder.
    private static func files() throws -> Files {
        let folder = try TestScratch.newFolder(named: "search-checkpoint")
        return Files(store: folder.appending(path: "store.sqlite"), search: folder.appending(path: "search.sqlite"))
    }

    /// `ATTACH` of `search` for a connection, as the file layer's attachment does it (without sealing, which is the
    /// file layer's to test).
    private static func attach(_ search: URL) -> @Sendable (SQLiteConnection) throws(SQLiteFailure) -> Void {
        let path = search.path(percentEncoded: false)
        return { connection throws(SQLiteFailure) in
            try connection.execute("ATTACH DATABASE '\(path)' AS search")
        }
    }

    /// A writer on `files.store` with `search` attached, both in WAL, reporting its commits to `checkpointer`.
    private static func writer(_ files: Files, reportingTo checkpointer: BackgroundCheckpointer) throws -> SQLiteConnection {
        let writer = try SQLiteConnection(path: files.store.path(percentEncoded: false), mode: .createIfMissing)
        try writer.execute("PRAGMA journal_mode = WAL")
        try writer.execute("PRAGMA wal_autocheckpoint = 0")
        try writer.execute("CREATE TABLE IF NOT EXISTS store_row (x)")
        try attach(files.search)(writer)
        try writer.execute("PRAGMA search.journal_mode = WAL")
        try writer.execute("CREATE TABLE IF NOT EXISTS search.search_row (x)")
        try writer.observeWALCommits { schema, frames in checkpointer.committed(schema, frames) }
        return writer
    }

    /// Commits `count` rows to the search file, one transaction each.
    private static func writeSearch(_ writer: SQLiteConnection, count: Int) throws {
        for index in 0..<count {
            try writer.execute("INSERT INTO search.search_row (x) VALUES (randomblob(3000 + \(index)))")
        }
    }

    /// With the search file followed, its log gets a pass of its own that copies its frames, and the store's file gets
    /// none. The order is forced: one commit at a time, each settled, until the first pass has run, which is judged
    /// (the old form judged whichever pass came last and failed on a busy machine, 2026-11-17); then one more pass
    /// with nothing written since, which must report the whole log copied. `PRAGMA wal_checkpoint` counts frames
    /// copied since the log began, not by this pass, so a pass with nothing new reports the log's size twice, never 0.
    /// Fails if the hook reported every commit as the store's (a store pass would run and the search log would grow
    /// unchecked), or if the checkpoint connection did not attach the file (the pass would fail).
    @Test func searchLogGetsItsOwnPass() async throws {
        // Arrange
        let files = try Self.files()
        let checkpointer = BackgroundCheckpointer(
            file: files.store, kind: .registry, grant: .sharedFile, profile: .host,
            policy: .passive(after: try CheckpointThreshold(frames: 20)),
            search: .attach(SearchCheckpointAttachment(attach: Self.attach(files.search), sealedWrites: { nil })))
        let writer = try Self.writer(files, reportingTo: checkpointer)

        // Act
        var first = await checkpointer.settled()
        var written = 0
        while first.searchPasses == 0, written < 200 {
            try Self.writeSearch(writer, count: 1)
            written += 1
            first = await checkpointer.settled()
        }
        checkpointer.committed(.attached(SearchFileModule.schemaName), WALFrameCount(frames: 1_000))
        let second = await checkpointer.settled()
        checkpointer.stop()
        _ = await checkpointer.settled()
        writer.close()

        // Assert
        #expect(first.passes == 0)
        #expect(first.searchPasses == 1)
        guard case .copied(let pass) = first.lastSearchPass else {
            Issue.record("the search file's first pass did not copy: \(String(describing: first.lastSearchPass))")
            return
        }
        #expect(pass.copiedFrames > 0)
        #expect(second.passes == 0)
        #expect(second.searchPasses == 2)
        guard case .copied(let full) = second.lastSearchPass else {
            Issue.record("the search file's second pass did not copy: \(String(describing: second.lastSearchPass))")
            return
        }
        #expect(full.logFrames > 0)
        #expect(full.copiedFrames == full.logFrames)
    }

    /// After each pass of the search file's log the checkpointer adds the file layer's count of sealed writes since
    /// its last report to `search_meta.sealedWrites`, so a kill (here: the checkpointer and the writer dropped without a
    /// last report) loses exactly the writes since the last pass (DC 2.8.4, 2.8.12). The layer's count is stood in for
    /// by a counter the writes raise, and the passes are driven one at a time (a commit reported over the threshold,
    /// then `settled`), so the stored value is known exactly. Fails if the count were stored only at a clean stop
    /// (nothing would be stored), or if a report added the whole count again instead of what is new (100 + 200 + 300).
    @Test func sealedWritesAreStoredAfterEachPass() async throws {
        // Arrange
        let files = try Self.files()
        let creator = try SQLiteConnection(path: files.search.path(percentEncoded: false), mode: .createIfMissing)
        try creator.registerFabricText()
        for statement in SearchFileModule.creation {
            try creator.execute("\(statement)")
        }
        creator.close()
        let layerCount = Mutex<UInt64>(0)
        let checkpointer = BackgroundCheckpointer(
            file: files.store, kind: .registry, grant: .sharedFile, profile: .host,
            policy: .passive(after: try CheckpointThreshold(frames: 20)),
            search: .attach(
                SearchCheckpointAttachment(
                    attach: Self.attach(files.search), sealedWrites: { layerCount.withLock { $0 } })))
        let writer = try Self.writer(files, reportingTo: BackgroundCheckpointer(
            file: files.store, kind: .registry, grant: .sharedFile, profile: .host, policy: .manual))

        // Act
        var passes: [Int] = []
        for _ in 0..<3 {
            for index in 0..<10 {
                layerCount.withLock { $0 += 10 }
                try writer.execute("INSERT INTO search.search_row (x) VALUES (randomblob(3000 + \(index)))")
            }
            checkpointer.committed(.attached(SearchFileModule.schemaName), WALFrameCount(frames: 1_000))
            passes.append(await checkpointer.settled().searchPasses)
        }
        layerCount.withLock { $0 += 7 }
        checkpointer.stop()
        _ = await checkpointer.settled()
        writer.close()
        let reader = try SQLiteConnection(path: files.search.path(percentEncoded: false), mode: .readOnly)
        let select = try reader.prepareUncached("SELECT value FROM search_meta WHERE key = 'sealedWrites'")
        _ = try select.step()
        let stored = select.column(at: 0)
        reader.close()

        // Assert
        #expect(passes == [1, 2, 3])
        #expect(stored == .integer(300))
    }

    /// After a pass that copies the whole log, the checkpointer records the `appliedCommit` it read just before the
    /// pass as `checkpointedCommit`; a later `appliedCommit` without a pass is not recorded; the next pass records it.
    /// The writer deletes outbox rows only up to it (search engine options 4.4). Fails if the bound were never recorded
    /// (outbox rows could never go) or if it ran ahead of what a pass copied.
    @Test func checkpointedCommitFollowsFullPasses() async throws {
        // Arrange
        let files = try Self.files()
        let creator = try SQLiteConnection(path: files.search.path(percentEncoded: false), mode: .createIfMissing)
        try creator.registerFabricText()
        for statement in SearchFileModule.creation {
            try creator.execute("\(statement)")
        }
        creator.close()
        let checkpointer = BackgroundCheckpointer(
            file: files.store, kind: .registry, grant: .sharedFile, profile: .host,
            policy: .passive(after: try CheckpointThreshold(frames: 20)),
            search: .attach(SearchCheckpointAttachment(attach: Self.attach(files.search), sealedWrites: { nil })))
        let writer = try Self.writer(files, reportingTo: BackgroundCheckpointer(
            file: files.store, kind: .registry, grant: .sharedFile, profile: .host, policy: .manual))
        func apply(_ commit: Int) throws {
            try writer.execute(
                "INSERT INTO search.search_meta (key, value) VALUES ('appliedCommit', \(commit)) ON CONFLICT (key) DO UPDATE SET value = excluded.value")
        }

        // Act
        try apply(5)
        checkpointer.committed(.attached(SearchFileModule.schemaName), WALFrameCount(frames: 1_000))
        let first = await checkpointer.settled().searchCheckpointedCommit
        try apply(9)
        let unpassed = await checkpointer.settled().searchCheckpointedCommit
        checkpointer.committed(.attached(SearchFileModule.schemaName), WALFrameCount(frames: 1_000))
        let second = await checkpointer.settled().searchCheckpointedCommit
        checkpointer.stop()
        _ = await checkpointer.settled()
        let select = try writer.prepareUncached("SELECT value FROM search.search_meta WHERE key = 'checkpointedCommit'")
        _ = try select.step()
        let stored = select.column(at: 0)
        try select.reset()
        writer.close()

        // Assert
        #expect(first == 5)
        #expect(unpassed == 5)
        #expect(second == 9)
        #expect(stored == .integer(9))
    }

    /// The move's mark follows the same full passes: after a pass that copies the whole log, the checkpointer records
    /// the `moveBatch` it read just before the pass as `checkpointedMoveBatch`; a later batch without a pass is not
    /// recorded; the next pass records it. Fails if the mark were never copied (the store could never mirror a
    /// finished conversation as moved) or if it ran ahead of what a pass copied (the store would mirror a batch a power
    /// cut can still lose).
    @Test func checkpointedMoveBatchFollowsFullPasses() async throws {
        // Arrange
        let files = try Self.files()
        let creator = try SQLiteConnection(path: files.search.path(percentEncoded: false), mode: .createIfMissing)
        try creator.registerFabricText()
        for statement in SearchFileModule.creation {
            try creator.execute("\(statement)")
        }
        creator.close()
        let checkpointer = BackgroundCheckpointer(
            file: files.store, kind: .registry, grant: .sharedFile, profile: .host,
            policy: .passive(after: try CheckpointThreshold(frames: 20)),
            search: .attach(SearchCheckpointAttachment(attach: Self.attach(files.search), sealedWrites: { nil })))
        let writer = try Self.writer(files, reportingTo: BackgroundCheckpointer(
            file: files.store, kind: .registry, grant: .sharedFile, profile: .host, policy: .manual))
        func batch(_ number: Int) throws {
            try writer.execute(
                "INSERT INTO search.search_meta (key, value) VALUES ('moveBatch', \(number)) ON CONFLICT (key) DO UPDATE SET value = excluded.value")
        }

        // Act
        try batch(3)
        checkpointer.committed(.attached(SearchFileModule.schemaName), WALFrameCount(frames: 1_000))
        let first = await checkpointer.settled().searchCheckpointedMoveBatch
        try batch(4)
        let unpassed = await checkpointer.settled().searchCheckpointedMoveBatch
        checkpointer.committed(.attached(SearchFileModule.schemaName), WALFrameCount(frames: 1_000))
        let second = await checkpointer.settled().searchCheckpointedMoveBatch
        checkpointer.stop()
        _ = await checkpointer.settled()
        let select = try writer.prepareUncached("SELECT value FROM search.search_meta WHERE key = 'checkpointedMoveBatch'")
        _ = try select.step()
        let stored = select.column(at: 0)
        try select.reset()
        writer.close()

        // Assert
        #expect(first == 3)
        #expect(unpassed == 3)
        #expect(second == 4)
        #expect(stored == .integer(4))
    }

    /// Without the search file followed, its commits schedule nothing: not a pass of the store's file and not one of
    /// the search file. Fails if an attached file's frames counted toward the store's threshold.
    @Test func unfollowedSearchFileSchedulesNothing() async throws {
        // Arrange
        let files = try Self.files()
        let checkpointer = BackgroundCheckpointer(
            file: files.store, kind: .registry, grant: .sharedFile, profile: .host,
            policy: .passive(after: try CheckpointThreshold(frames: 20)))
        let writer = try Self.writer(files, reportingTo: checkpointer)

        // Act
        try Self.writeSearch(writer, count: 40)
        let history = await checkpointer.settled()
        checkpointer.stop()
        _ = await checkpointer.settled()
        writer.close()

        // Assert
        #expect(history.passes == 0)
        #expect(history.searchPasses == 0)
    }
}
