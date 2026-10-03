package import FabricStore
package import FabricWork

/// A data migration run as a deferred job (DC 2.6, 5.5): `anyOwner`, at the most urgent priority, one
/// bounded chunk per fenced transaction.
///
/// The plan is the cursor read from a snapshot; the commit re-reads the cursor inside its transaction and
/// writes nothing when another owner moved it since (`discardedStale`, backbone 6.3), so a handover between
/// the app and the agent never runs a chunk twice. The chunk itself, its cursor update and its crash point
/// are `WriteTransaction.runMigrationChunk`'s.
///
/// ```swift
/// var jobs = DeferredJobRegistry()
/// try jobs.register(DataMigrationJob(EventDigestBackfill()))
/// ```
package struct DataMigrationJob<Migration: DataMigration>: DeferredJob {
    /// The cursor the chunk starts after.
    package typealias Plan = MigrationCursor
    /// The same cursor: a data migration does its work inside the transaction.
    package typealias Output = MigrationCursor

    /// The migration.
    private let migration: Migration

    /// The job of `migration`.
    package init(_ migration: Migration) {
        self.migration = migration
    }

    /// `migration.<job id>`.
    package static var name: JobName { JobName("migration.\(Migration.id.rawValue)") }
    /// Either owner: an account only the agent serves must not run new code on half-migrated data for weeks
    /// (attack R2-INTEGRITY-14).
    package static var drainPolicy: DrainPolicy { .anyOwner }
    /// Level 1, with bootstrap chunks (DC 5.5).
    package static var priority: JobPriority { .urgent }

    /// The stored cursor, or `drained` when the job's row is gone.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<Plan> {
        switch try snapshot.migrationJob(Migration.id) {
        case .running(let progress): .chunk(progress.cursor)
        case .complete: .drained
        }
    }

    /// Nothing happens outside the transaction.
    package func compute(_ plan: Plan) async throws(JobFailure) -> Output {
        plan
    }

    /// Runs one chunk if the cursor is unchanged.
    package func commit(_ output: Output, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        switch try txn.runMigrationChunk(migration, expecting: output) {
        case .progressed(let processed), .finished(let processed): .progressed(processed: Int(clamping: processed))
        case .stale: .discardedStale
        case .complete: .drained
        }
    }
}
