internal import FabricCore
internal import FabricSQLite

/// One running data migration: its row in `migration_job` (DC 2.6).
///
/// A job has a row from the schema step that starts it until the chunk that finishes it, which deletes the
/// row; no row therefore means the job is complete (it can never mean "not started", because the start is
/// part of the step's own transaction).
package struct MigrationJobProgress: Sendable, Hashable {
    /// The job.
    package let job: DataMigrationJobID
    /// Where the next chunk starts.
    package let cursor: MigrationCursor
    /// Items processed of the estimate.
    package let fraction: MigrationFraction
}

/// What the store records about one data migration.
package enum MigrationJobLookup: Sendable, Hashable {
    /// The job has a row: it is running.
    case running(MigrationJobProgress)
    /// The job has no row: it finished (or this store never needed it).
    case complete

    /// The rows the lookup read, for the store's read tally (`StoreReadWork`).
    var rowsRead: Int {
        switch self {
        case .running: 1
        case .complete: 0
        }
    }
}

/// What running one chunk of a data migration did.
package enum DataMigrationChunkOutcome: Sendable, Hashable {
    /// The chunk committed this many items and more remain.
    case progressed(processed: Int64)
    /// The chunk committed the last items and deleted the job's row.
    case finished(processed: Int64)
    /// The stored cursor is not the one the chunk was planned from (another owner moved it); nothing written.
    case stale
    /// The job has no row: it is complete.
    case complete
}

extension ReadTransaction {
    /// The job's row in this snapshot.
    package func migrationJob(_ job: DataMigrationJobID) throws(StoreFailure) -> MigrationJobLookup {
        try counted(rows: \.rowsRead) { connection throws(StoreFailure) in try MigrationJobs.lookup(job, on: connection) }
    }

    /// Every running data migration in this snapshot, in job order.
    package func runningMigrationJobs() throws(StoreFailure) -> [MigrationJobProgress] {
        try query(MigrationJobListQuery.all, NoBindings())
    }
}

extension WriteTransaction {
    /// The job's row as this transaction sees it.
    package func migrationJob(_ job: DataMigrationJobID) throws(StoreFailure) -> MigrationJobLookup {
        try MigrationJobs.lookup(job, on: connection)
    }

    /// Records the start of a data migration with its estimate; a job that already has a row keeps it.
    package mutating func startMigrationJob(_ job: DataMigrationJobID, total: Int64) throws(StoreFailure) {
        try execute(MigrationJobStartStatement.start, Parameters(job.rawValue, total), effect: .bookkeeping)
    }

    /// Runs the next chunk of `migration` if the stored cursor is still `expected`, moving the cursor (or
    /// deleting the finished job's row) in this same transaction.
    ///
    /// The crash point `migration.inDataChunk(k)`, where `k` is the number of items processed before the
    /// chunk, is reached after the chunk's writes and before the commit, so a kill there rolls the chunk back
    /// with its cursor (`dataMigrationHaltedInAndAfterEveryChunkEqualsUninterrupted`).
    package mutating func runMigrationChunk(_ migration: some DataMigration, expecting expected: MigrationCursor)
        throws(StoreFailure) -> DataMigrationChunkOutcome
    {
        guard case .running(let progress) = try migrationJob(type(of: migration).id) else {
            return .complete
        }
        guard progress.cursor == expected else {
            return .stale
        }
        let outcome = try record(try migration.migrateChunk(after: progress.cursor, in: &self), of: type(of: migration).id)
        try CrashSite.reach(CrashPoint("migration.inDataChunk", index: Int(clamping: progress.fraction.processed)))
        return outcome
    }

    /// Moves the job's cursor after an advancing chunk, or deletes its row after the finishing one.
    private mutating func record(_ chunk: DataMigrationChunk, of job: DataMigrationJobID) throws(StoreFailure)
        -> DataMigrationChunkOutcome
    {
        switch chunk {
        case .advanced(let cursor, let processed):
            try execute(
                MigrationJobAdvanceStatement.advance, Parameters(job.rawValue, cursor.bytes, processed),
                effect: .bookkeeping)
            return .progressed(processed: processed)
        case .finished(let processed):
            try execute(MigrationJobFinishStatement.finish, job.rawValue, effect: .bookkeeping)
            return .finished(processed: processed)
        }
    }
}

/// Reads of `migration_job` shared by both transaction kinds.
private enum MigrationJobs {
    /// The row of `job`, if any.
    static func lookup(_ job: DataMigrationJobID, on connection: SQLiteConnection) throws(StoreFailure)
        -> MigrationJobLookup
    {
        switch try StatementRunner.rows(MigrationJobLookupQuery.one, job.rawValue, on: connection).first {
        case .some(let progress): .running(progress)
        case .none: .complete
        }
    }
}

/// Where a crash point that asks to fail turns into a thrown failure.
enum CrashSite {
    /// Reaches `point`; an armed `fail` rule throws a `storeInvariant` constraint naming the point, which rolls
    /// the enclosing transaction back like any failure.
    static func reach(_ point: CrashPoint) throws(StoreFailure) {
        guard case .fail = point.reach() else {
            return
        }
        throw .constraint(ConstraintName(kind: .storeInvariant, detail: "injected failure at \(point.text)"))
    }
}

/// Reads one `migration_job` row.
private enum MigrationJobLookupQuery: StoreQuery {
    /// The row of one job.
    case one

    /// The job identifier.
    typealias Bindings = String
    /// The row.
    typealias Row = MigrationJobProgress

    /// The SQL.
    var sql: StaticString { "SELECT job_id, cursor, processed, total FROM migration_job WHERE job_id = ?" }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
}

/// Reads every `migration_job` row.
private enum MigrationJobListQuery: StoreQuery {
    /// Every running job.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = MigrationJobProgress

    /// The SQL.
    var sql: StaticString { "SELECT job_id, cursor, processed, total FROM migration_job ORDER BY job_id" }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
}

/// Inserts a new job with an empty cursor; a job that already has a row keeps it.
private enum MigrationJobStartStatement: StoreStatement {
    /// The insert.
    case start

    /// The job and its estimate.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO migration_job (job_id, cursor, processed, total) VALUES (?, x'', 0, ?) ON CONFLICT DO NOTHING"
    }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
}

/// Moves a job's cursor and adds the chunk's items.
private enum MigrationJobAdvanceStatement: StoreStatement {
    /// The update.
    case advance

    /// The job, the new cursor and the chunk's items.
    typealias Bindings = Parameters<String, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString { "UPDATE migration_job SET cursor = ?2, processed = processed + ?3 WHERE job_id = ?1" }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
}

/// Deletes a finished job's row.
private enum MigrationJobFinishStatement: StoreStatement {
    /// The delete.
    case finish

    /// The job.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM migration_job WHERE job_id = ?" }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
}

extension MigrationJobProgress: SQLRowDecodable {
    /// Decodes `job_id, cursor, processed, total`; a negative count is `corruptRow(.outOfRange)`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let processed = try row.int64(2)
        let total = try row.int64(3)
        do throws(MigrationFractionError) {
            fraction = try MigrationFraction(processed: processed, total: total)
        } catch {
            switch error {
            case .negativeProcessed: throw row.failure(2, .outOfRange)
            case .negativeTotal: throw row.failure(3, .outOfRange)
            }
        }
        job = DataMigrationJobID(try row.text(0))
        cursor = MigrationCursor(bytes: try row.blob(1))
    }
}
