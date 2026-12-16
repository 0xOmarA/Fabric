package import FabricCore
internal import FabricSQLite

/// The checkpoint policy of an account store (backbone 5.2, DC 2.1, 16; attack R1-IC-13).
///
/// The writer connection never checkpoints, not even inside a commit (`wal_autocheckpoint = 0`): its
/// `BackgroundCheckpointer` runs `PASSIVE` passes on a connection of its own between transactions. `TRUNCATE`
/// runs only from the compaction job, through this type, on a separate connection with `busy_timeout = 0`:
/// readers in other processes are invisible to the owner, so the checkpoint must never wait for them, and a
/// reader holding the WAL turns it into `deferred`, retried at the next compaction and never a fault.
package struct WALCheckpointer: Sendable {
    /// The store.
    private let store: StoreLocation
    /// The writer's lease as a grant to write the store: once it is released, the checkpoint is refused.
    private let grant: WriteGrant
    /// The process's connection sizes.
    private let profile: ConnectionProfile
    /// Where the checkpoint's connection counts (backbone 6.4).
    private let census: ResourceCensus

    /// A checkpointer for the store `writer` owns, under its lease, whose connection counts in `census`: a composition
    /// passes its own, the default is a census nobody reads.
    package init(writer: FencedWriter, profile: ConnectionProfile, census: ResourceCensus = .standalone()) {
        self.census = census
        store = writer.store
        grant = writer.grant
        self.profile = profile
    }

    /// Runs `PRAGMA wal_checkpoint(TRUNCATE)` on a fresh connection, on a dedicated thread.
    package func truncate() async throws(StoreFailure) -> CheckpointOutcome {
        let store = store
        let grant = grant
        let profile = profile
        let census = census
        let result = await DedicatedThread.run(.localWork) {
            Result { () throws(StoreFailure) in try Self.truncateBlocking(store, grant: grant, profile: profile, census: census) }
        }
        return try result.get()
    }

    /// The blocking checkpoint, on a connection counted in `census`.
    private static func truncateBlocking(
        _ store: StoreLocation, grant: WriteGrant, profile: ConnectionProfile, census: ResourceCensus
    ) throws(StoreFailure) -> CheckpointOutcome {
        let connection = try ConnectionOpener(kind: .accountStore, profile: profile, census: census)
            .open(store.paths.store, as: .checkpoint(grant))
        defer { connection.close() }
        do {
            try truncate(on: connection)
            return .truncated
        } catch .busy {
            return .deferred
        }
    }

    /// The first column is the busy flag. The two frame counts are unused. A missing result
    /// cannot confirm that truncation finished, so treat it the same way as a busy reader.
    static func truncate(on connection: SQLiteConnection) throws(StoreFailure) {
        guard try StatementRunner.rows(truncateQuery, NoBindings(), on: connection).first == 0 else {
            throw .busy
        }
    }

    /// This pragma names no table and belongs to the core module.
    private static let truncateQuery: some StoreQuery<NoBindings, Int64> = CoreModule.query(
        "PRAGMA wal_checkpoint(TRUNCATE)"
    )
}

/// What a `TRUNCATE` checkpoint achieved.
package enum CheckpointOutcome: Sendable, Equatable {
    /// Every frame was copied into the database and the WAL was truncated to zero bytes.
    case truncated
    /// A reader (in any process) holds the WAL; nothing was waited for, the next compaction retries.
    case deferred
}
