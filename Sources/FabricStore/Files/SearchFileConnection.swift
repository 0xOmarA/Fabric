package import FabricCore
package import FabricSQLite
package import Foundation

/// The search side's writing connection to the account's search file (DC 2.8; search engine options 4.1): a store
/// connection under the owner's grant with the file attached as `search` for writing, its transactions, and the
/// checkpointer that follows the file's log (`SearchCheckpoint.sealed`), so its commits move the file's
/// `checkpointedCommit`, `checkpointedMoveBatch` and `sealedWrites` forward. One per writer; `close()` when done or
/// when the file is replaced. Its transactions have `SharedDatabase`'s signatures, so the writer's live index takes
/// either through one protocol.
///
/// A write transaction begins `DEFERRED`: SQLite then takes the write lock of `search` alone at the first write, where
/// `IMMEDIATE` would take it on every attached database, the store's included, and every search write would hold off
/// the store's writer. This is the file's only writing connection, so the upgrade from read to write never waits.
/// Every pragma it runs names `search`: an unqualified one applies to the store.
///
/// ```swift
/// let connection = try handle.writerConnection()
/// try await connection.write { txn throws(StoreFailure) in try txn.execute(RecordWrite.upsert, bindings) }
/// ```
package actor SearchFileConnection {
    /// The connection, `search` attached for writing.
    private let connection: SQLiteConnection
    /// Follows the search file's log.
    package nonisolated let checkpointer: BackgroundCheckpointer

    /// `connection`, a writer of the account store at `store` with `attachment` attached for writing, its search log
    /// followed under `policy`, `onSearchCheckpoint` told each new `checkpointedCommit` (on the checkpointer's queue; it
    /// must return at once); closed when the checkpointer cannot be attached.
    package init(
        _ connection: sending SQLiteConnection, store: URL, attachment: SearchFileAttachment, grant: WriteGrant,
        profile: ConnectionProfile, census: ResourceCensus, policy: CheckpointPolicy = .standard,
        onSearchCheckpoint: (@Sendable (Int64) -> Void)? = nil
    ) throws(StoreFailure) {
        do throws(StoreFailure) {
            checkpointer = try BackgroundCheckpointer.attached(
                to: connection, file: store, kind: .accountStore, grant: grant, profile: profile, policy: policy, census: census,
                search: .sealed(attachment), searchCheckpointed: onSearchCheckpoint)
        } catch {
            connection.close()
            throw error
        }
        self.connection = connection
    }

    /// Runs `body` in one write transaction: `BEGIN DEFERRED`, `body`, `COMMIT`; anything `body` throws rolls it back.
    package func write<Value: Sendable>(
        _ body: @Sendable (inout DatabaseTransaction) throws(StoreFailure) -> Value
    ) throws(StoreFailure) -> Value {
        try StatementRunner.script("BEGIN DEFERRED;", on: connection)
        do {
            var transaction = DatabaseTransaction(connection: connection, sealing: .notUsed)
            let value = try body(&transaction)
            try StatementRunner.script("COMMIT;", on: connection)
            return value
        } catch {
            try? StatementRunner.script("ROLLBACK;", on: connection)
            throw error
        }
    }

    /// Runs `body` in one read transaction: the store and the search file in one snapshot.
    package func read<Value: Sendable>(
        _ body: @Sendable (borrowing DatabaseTransaction) throws(StoreFailure) -> Value
    ) throws(StoreFailure) -> Value {
        try StatementRunner.script("BEGIN DEFERRED;", on: connection)
        do {
            let transaction = DatabaseTransaction(connection: connection, sealing: .notUsed)
            let value = try body(transaction)
            try StatementRunner.script("COMMIT;", on: connection)
            return value
        } catch {
            try? StatementRunner.script("ROLLBACK;", on: connection)
            throw error
        }
    }

    /// Copies the search file's log into the file and empties it (`PRAGMA search.wal_checkpoint(TRUNCATE)`), waiting
    /// for its readers: the writer's step before sign-out or a key change.
    package func truncateLog() throws(StoreFailure) {
        try StatementRunner.script("PRAGMA search.wal_checkpoint(TRUNCATE);", on: connection)
    }

    /// Gives the search file's free pages back to the disk (`PRAGMA search.incremental_vacuum`; the file is created
    /// with `auto_vacuum = INCREMENTAL`).
    package func releaseFreePages() throws(StoreFailure) {
        try StatementRunner.script("PRAGMA search.incremental_vacuum;", on: connection)
    }

    /// Stops the checkpointer and closes the connection.
    package func close() async {
        checkpointer.stop()
        _ = await checkpointer.settled()
        connection.close()
    }
}
