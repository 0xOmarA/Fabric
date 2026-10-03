internal import FabricCore
internal import FabricSQLite

/// The checkpoint policy of an account store (backbone 5.2, DC 2.1, 16; attack R1-IC-13).
///
/// The writer connection never checkpoints explicitly: it relies on `PASSIVE` auto-checkpoints every 4,000
/// WAL pages. `TRUNCATE` runs only from the compaction job, through this type, on a separate connection with
/// `busy_timeout = 0`: readers in other processes are invisible to the owner, so the checkpoint must never
/// wait for them, and a reader holding the WAL turns it into `deferred`, retried at the next compaction and
/// never a fault.
package struct WALCheckpointer: Sendable {
    /// The store.
    private let store: StoreLocation
    /// The process's connection sizes.
    private let profile: ConnectionProfile

    /// A checkpointer for `store`.
    package init(store: StoreLocation, profile: ConnectionProfile) {
        self.store = store
        self.profile = profile
    }

    /// Runs `PRAGMA wal_checkpoint(TRUNCATE)` on a fresh connection, on a dedicated thread.
    package func truncate() async throws(StoreFailure) -> CheckpointOutcome {
        let store = store
        let profile = profile
        let result = await DedicatedThread.run {
            Result { () throws(StoreFailure) in try Self.truncateBlocking(store, profile: profile) }
        }
        return try result.get()
    }

    /// The blocking checkpoint.
    private static func truncateBlocking(_ store: StoreLocation, profile: ConnectionProfile) throws(StoreFailure)
        -> CheckpointOutcome
    {
        let connection = try ConnectionOpener(kind: .accountStore, profile: profile)
            .open(store.paths.store, as: .checkpoint, mode: .existingOnly)
        defer { connection.close() }
        let rows: [CheckpointRow]
        do {
            rows = try StatementRunner.rows(CheckpointQuery.truncate, NoBindings(), on: connection)
        } catch .busy {
            return .deferred
        }
        guard let row = rows.first else {
            return .deferred
        }
        return row.busy == 0 ? .truncated(framesCheckpointed: row.checkpointed) : .deferred
    }
}

/// What a `TRUNCATE` checkpoint achieved.
package enum CheckpointOutcome: Sendable, Equatable {
    /// Every frame was copied into the database and the WAL was truncated to zero bytes.
    case truncated(framesCheckpointed: Int64)
    /// A reader (in any process) holds the WAL; nothing was waited for, the next compaction retries.
    case deferred
}

/// The row `PRAGMA wal_checkpoint` returns.
private struct CheckpointRow: SQLRowDecodable, Sendable {
    /// 1 when the checkpoint could not complete.
    let busy: Int64
    /// Frames copied into the database.
    let checkpointed: Int64

    /// Decodes `busy, log, checkpointed`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        busy = try row.int64(0)
        checkpointed = try row.int64(2)
    }
}

/// The checkpoint pragma.
private enum CheckpointQuery: StoreQuery {
    /// `TRUNCATE` mode.
    case truncate

    /// No parameters.
    typealias Bindings = NoBindings
    /// The result row.
    typealias Row = CheckpointRow

    /// The SQL.
    var sql: StaticString { "PRAGMA wal_checkpoint(TRUNCATE)" }
    /// The core module.
    var module: SchemaModuleID { .core }
}
