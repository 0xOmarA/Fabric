import FabricCore
import FabricSQLite
@testable import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The search side's writing connection (`SearchFileConnection`, DC 2.8): its transactions leave the store's writer
/// free, roll back what a failing body wrote, and its commits move the file's `checkpointedCommit` forward through
/// the checkpointer that follows the sealed file's log.
@Suite(.scratchDirectory)
struct SearchFileConnectionTests {
    /// A store-like file with one table of its own, and the writing connection over it with the sealed search file
    /// created and attached; `policy` decides when its checkpointer runs.
    private static func opened(
        _ name: String, policy: CheckpointPolicy = .manual, onSearchCheckpoint: (@Sendable (Int64) -> Void)? = nil
    ) throws -> (files: SealedSearchFolder, connection: SearchFileConnection) {
        let files = try SealedSearchFolder.make(name)
        let attachment = SearchFileAttachment(file: files.search, key: SealedKeys.key(), sealedBefore: 0)
        let writer = try SearchFileScratch.writer(files.store, search: attachment)
        try writer.execute("CREATE TABLE IF NOT EXISTS store_row (x)")
        let connection = try SearchFileScratch.searchConnection(
            wrapping: writer, store: files.store, search: attachment, policy: policy, onSearchCheckpoint: onSearchCheckpoint)
        return (files, connection)
    }

    /// While a search write transaction is open (its first write done), another connection of the store takes the
    /// store's write lock at once and commits: the search write locks `search` alone. Fails if the transaction began
    /// `IMMEDIATE`, which locks every attached database, the store's included (the store's writer would get `busy`).
    @Test func aSearchWriteLeavesTheStoresWriterFree() async throws {
        // Arrange
        let (files, connection) = try Self.opened("free")
        let store = files.store.path(percentEncoded: false)

        // Act
        let storeCommitted = try await connection.write { txn throws(StoreFailure) in
            try txn.execute(SearchMetaTestWrite.set, Parameters("appliedCommit", Int64(3)))
            return Self.storeWriterCommits(store)
        }
        let applied = try await connection.read { txn throws(StoreFailure) in try txn.query(SearchMetaTestRead.value, "appliedCommit").first }
        await connection.close()

        // Assert
        #expect(storeCommitted)
        #expect(applied == 3)
    }

    /// Whether another connection of the store at `path` takes the store's write lock at once and commits a row.
    private static func storeWriterCommits(_ path: String) -> Bool {
        guard let store = try? SQLiteConnection(path: path, mode: .existingOnly) else {
            return false
        }
        defer { store.close() }
        do {
            try store.setBusyTimeout(milliseconds: 0)
            try store.execute("BEGIN IMMEDIATE")
            try store.execute("INSERT INTO store_row (x) VALUES (1)")
            try store.execute("COMMIT")
            return true
        } catch {
            try? store.execute("ROLLBACK")
            return false
        }
    }

    /// The checkpoint connection advances the metadata after a deferred transaction took its
    /// snapshot. Its first write must fail. The next read must be able to commit on this same
    /// connection before any retry runs the failed statement again.
    @Test func aBusyWriteLeavesTheNextReadAbleToCommit() async throws {
        // Arrange
        let (files, connection) = try Self.opened("write-conflict")
        let store = files.store
        let attachment = SearchFileAttachment(file: files.search, key: SealedKeys.key(), sealedBefore: 0)

        // Act
        let failed: StoreFailure?
        do throws(StoreFailure) {
            try await connection.write { txn throws(StoreFailure) in
                _ = try txn.query(SearchMetaTestRead.value, "appliedCommit")
                let other = try SearchFileScratch.checkpointer(store, search: attachment)
                defer { other.close() }
                do throws(SQLiteFailure) {
                    try other.execute("INSERT INTO search.search_meta (key, value) VALUES ('checkpointedCommit', 7)")
                } catch {
                    throw StoreFailure(error)
                }
                try txn.execute(SearchMetaTestWrite.set, Parameters("appliedCommit", Int64(9)))
            }
            failed = nil
        } catch {
            failed = error
        }
        let visible = try await connection.read { txn throws(StoreFailure) in try txn.query(SearchMetaTestRead.value, "checkpointedCommit").first }
        try await connection.write { txn throws(StoreFailure) in try txn.execute(SearchMetaTestWrite.set, Parameters("appliedCommit", Int64(10))) }
        let applied = try await connection.read { txn throws(StoreFailure) in try txn.query(SearchMetaTestRead.value, "appliedCommit").first }
        await connection.close()

        // Assert
        #expect(failed == .busy)
        #expect(visible == 7)
        #expect(applied == 10)
    }

    /// A body that throws after writing leaves nothing behind, and the next transaction runs. Fails if the
    /// transaction were not rolled back (the row would stay, or the next `BEGIN` would fail inside an open one).
    @Test func aFailingBodyWritesNothing() async throws {
        // Arrange
        let (_, connection) = try Self.opened("rollback")

        // Act
        let failed: StoreFailure?
        do throws(StoreFailure) {
            try await connection.write { txn throws(StoreFailure) in
                try txn.execute(SearchMetaTestWrite.set, Parameters("appliedCommit", Int64(9)))
                throw .io(code: 5)
            }
            failed = nil
        } catch {
            failed = error
        }
        try await connection.write { txn throws(StoreFailure) in try txn.execute(SearchMetaTestWrite.set, Parameters("moveBatch", Int64(1))) }
        let applied = try await connection.read { txn throws(StoreFailure) in try txn.query(SearchMetaTestRead.value, "appliedCommit").first }
        let batch = try await connection.read { txn throws(StoreFailure) in try txn.query(SearchMetaTestRead.value, "moveBatch").first }
        await connection.close()

        // Assert
        #expect(failed == .io(code: 5))
        #expect(applied == nil)
        #expect(batch == 1)
    }

    /// A commit through the connection is followed by its checkpointer: once a pass of the sealed file's log ran, the
    /// file's `checkpointedCommit` is the `appliedCommit` committed before it, and the layer's sealed writes are
    /// counted. Fails if the connection's commits reached no checkpointer that follows the search file (nothing
    /// would ever be recorded, and the writer could never trim its outbox), or if the checkpoint connection did not
    /// open the file through the sealed layer (its read of `appliedCommit` would fail).
    @Test func aCommitMovesTheCheckpointedCommitForward() async throws {
        // Arrange
        let (_, connection) = try Self.opened("checkpointed", policy: .passive(after: try CheckpointThreshold(frames: 1)))

        // Act
        try await connection.write { txn throws(StoreFailure) in try txn.execute(SearchMetaTestWrite.set, Parameters("appliedCommit", Int64(7))) }
        let history = await connection.checkpointer.settled()
        let sealed = try await connection.read { txn throws(StoreFailure) in try txn.query(SearchMetaTestRead.value, "sealedWrites").first }
        await connection.close()

        // Assert
        #expect(history.searchPasses >= 1)
        #expect(history.searchCheckpointedCommit == 7)
        #expect((sealed ?? 0) > 0)
    }

    /// Each pass that records a new `checkpointedCommit` tells the search side that commit, once: the writer then
    /// drains, so what became durable leaves the outbox on an idle account. A pass that records the same commit again
    /// tells nothing. A pass of the search log is forced after each write, so the repeated commit has a pass of its own
    /// (passes the hook schedules may coalesce). Fails if the connection's checkpointer never told (an idle account's
    /// last rows would stay until the next commit), or told every pass (a drain after every pass for nothing).
    @Test func aCheckpointTellsItsNewCommitOnce() async throws {
        // Arrange
        let told = Mutex<[Int64]>([])
        let (_, connection) = try Self.opened(
            "told", policy: .passive(after: try CheckpointThreshold(frames: 1)), onSearchCheckpoint: { commit in told.withLock { $0.append(commit) } })

        // Act
        for commit in [Int64(7), 7, 9] {
            try await connection.write { txn throws(StoreFailure) in try txn.execute(SearchMetaTestWrite.set, Parameters("appliedCommit", commit)) }
            _ = await connection.checkpointer.settled()
            connection.checkpointer.committed(.attached(SearchFileModule.schemaName), WALFrameCount(frames: 1_000))
            _ = await connection.checkpointer.settled()
        }
        await connection.close()

        // Assert
        #expect(told.withLock { $0 } == [7, 9])
    }
}

/// Sets one `search_meta` value.
enum SearchMetaTestWrite: StoreStatement {
    /// One value.
    case set

    /// The key and the value.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO search.search_meta (key, value) VALUES (?1, ?2) ON CONFLICT (key) DO UPDATE SET value = excluded.value"
    }
    /// The search file's module.
    var module: SchemaModuleID { .searchFile }
}

/// Reads one `search_meta` value.
enum SearchMetaTestRead: StoreQuery {
    /// One value.
    case value

    /// The key.
    typealias Bindings = String
    /// The value.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT value FROM search.search_meta WHERE key = ?1" }
    /// The search file's module.
    var module: SchemaModuleID { .searchFile }
}
