package import FabricCore
package import FabricSQLite
package import Foundation

/// The search side's writing connection to the account's search file (DC 2.8; search engine options 4.1): a store
/// connection under the owner's grant with the file attached as `search` for writing, its transactions, and the
/// checkpointer that follows the file's log (`SearchCheckpoint.sealed`), so its commits move the file's
/// `checkpointedCommit`, `checkpointedMoveBatch` and `sealedWrites` forward. One per writer, used on the writer's own
/// serial queue; `close()` when done or when the file is replaced.
///
/// A write transaction begins `DEFERRED`: SQLite then takes the write lock of `search` alone at the first write, where
/// `IMMEDIATE` would take it on every attached database, the store's included, and every search write would hold off
/// the store's writer. This is the file's only writing connection, so the upgrade from read to write never waits.
///
/// ```swift
/// let connection = try handle.writerConnection()
/// try connection.write { txn throws(StoreFailure) in try txn.execute(RecordWrite.upsert, bindings) }
/// ```
package final class SearchFileConnection {
    /// The connection, `search` attached for writing.
    private let connection: SQLiteConnection
    /// Follows the search file's log.
    package let checkpointer: BackgroundCheckpointer

    /// `connection`, a writer of the account store at `store` with `attachment` attached for writing, its search log
    /// followed under `policy`.
    package init(
        _ connection: SQLiteConnection, store: URL, attachment: SearchFileAttachment, grant: WriteGrant, profile: ConnectionProfile,
        census: ResourceCensus, policy: CheckpointPolicy = .standard
    ) throws(StoreFailure) {
        checkpointer = try BackgroundCheckpointer.attached(
            to: connection, file: store, kind: .accountStore, grant: grant, profile: profile, policy: policy, census: census,
            search: .sealed(attachment))
        self.connection = connection
    }

    /// One write transaction: `BEGIN DEFERRED`, `body`, `COMMIT`; anything `body` throws rolls it back.
    package func write<Value>(_ body: (inout DatabaseTransaction) throws(StoreFailure) -> Value) throws(StoreFailure) -> Value {
        try StatementRunner.script("BEGIN DEFERRED;", on: connection)
        var transaction = DatabaseTransaction(connection: connection, sealing: .notUsed)
        do {
            let value = try body(&transaction)
            try StatementRunner.script("COMMIT;", on: connection)
            return value
        } catch {
            try? StatementRunner.script("ROLLBACK;", on: connection)
            throw error
        }
    }

    /// One read transaction: the store and the search file in one snapshot.
    package func read<Value>(_ body: (borrowing DatabaseTransaction) throws(StoreFailure) -> Value) throws(StoreFailure) -> Value {
        try StatementRunner.script("BEGIN DEFERRED;", on: connection)
        let transaction = DatabaseTransaction(connection: connection, sealing: .notUsed)
        do {
            let value = try body(transaction)
            try StatementRunner.script("COMMIT;", on: connection)
            return value
        } catch {
            try? StatementRunner.script("ROLLBACK;", on: connection)
            throw error
        }
    }

    /// Stops the checkpointer and closes the connection.
    package func close() async {
        checkpointer.stop()
        _ = await checkpointer.settled()
        connection.close()
    }
}
