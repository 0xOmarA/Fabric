/// A data transform too large for one schema step, run after the first frame as a resumable deferred job
/// (DC 2.6, `MigrationFollowUp.dataJob`; C24, C84).
///
/// The schema step that names the job starts it in its own transaction (`Migrator`), so a kill between the
/// step and the job can never lose it. Each chunk runs in one fenced transaction that applies the transform
/// to the next items after the stored cursor and moves the cursor in `migration_job` together with them, so a
/// kill inside a chunk rolls both back and the next owner resumes exactly where the last committed chunk
/// ended. Jobs are `anyOwner` (attack R2-INTEGRITY-14): a chunk must stay under 50 ms with the agent's cache
/// sizes, which the migration enforces by bounding how many items one chunk touches.
///
/// ```swift
/// struct EventDigestBackfill: DataMigration {
///     static let id = DataMigrationJobID("eventDigest")
///     func estimateTotal(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 { ... count ... }
///     func migrateChunk(after cursor: MigrationCursor, in txn: inout WriteTransaction)
///         throws(StoreFailure) -> DataMigrationChunk { ... 500 rows after cursor ... }
/// }
/// ```
package protocol DataMigration: Sendable {
    /// The job's identifier, as the schema step's `MigrationFollowUp.dataJob` names it.
    static var id: DataMigrationJobID { get }
    /// The number of items the job will process, fixed when the job starts; read in the step's transaction.
    func estimateTotal(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64
    /// Transforms the next bounded chunk of items after `cursor` inside `txn`.
    func migrateChunk(after cursor: MigrationCursor, in txn: inout WriteTransaction) throws(StoreFailure)
        -> DataMigrationChunk
}

/// The resumption point of a data migration (`migration_job.cursor`), in an encoding the job defines.
package struct MigrationCursor: Sendable, Hashable {
    /// The encoded position; empty before the first chunk.
    package let bytes: [UInt8]

    /// A cursor from its encoding.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// The position before the first item.
    package static let start = MigrationCursor(bytes: [])

    /// A cursor after the item whose 64-bit key is `key` (big-endian, so cursors sort like keys).
    package init(after key: Int64) {
        bytes = (0..<8).reversed().map { UInt8(truncatingIfNeeded: key >> (8 * $0)) }
    }

    /// The 64-bit key a cursor made by `init(after:)` holds; `start` holds none.
    package var key: MigrationCursorKey {
        guard bytes.count == 8 else {
            return bytes.isEmpty ? .beforeFirst : .notAKey
        }
        return .after(bytes.reduce(Int64(0)) { ($0 << 8) | Int64($1) })
    }
}

/// What a cursor says about a 64-bit key position.
package enum MigrationCursorKey: Sendable, Hashable {
    /// The job has not processed any item.
    case beforeFirst
    /// The job has processed every item up to and including this key.
    case after(Int64)
    /// The cursor uses another encoding.
    case notAKey
}

/// What one chunk did.
package enum DataMigrationChunk: Sendable, Hashable {
    /// Items were transformed; more remain after `cursor`.
    case advanced(to: MigrationCursor, processed: Int64)
    /// The last items were transformed; the job is complete.
    case finished(processed: Int64)
}

/// How far a data migration has come: items processed of the estimate fixed when it started.
package struct MigrationFraction: Sendable, Hashable {
    /// Items processed so far.
    package let processed: Int64
    /// The estimate; processing may exceed it when items were added after the job started.
    package let total: Int64

    /// A fraction from its counts, as `migration_job` stores them; a negative count is refused, so every
    /// fraction holds two non-negative counts and `fraction` stays within 0 to 1.
    package init(processed: Int64, total: Int64) throws(MigrationFractionError) {
        guard processed >= 0 else {
            throw .negativeProcessed(processed)
        }
        guard total >= 0 else {
            throw .negativeTotal(total)
        }
        self.processed = processed
        self.total = total
    }

    /// The share done, from 0 to 1; an estimate of zero items counts as done.
    package var fraction: Double {
        guard total > 0 else {
            return 1
        }
        return min(1, Double(processed) / Double(total))
    }
}

/// Lookup of the backfill a schema step requests.
package struct DataMigrationCatalog: Sendable {
    /// Migrations by identifier.
    private let migrations: [DataMigrationJobID: any DataMigration]

    /// A catalog of `migrations`; two migrations with one identifier are refused.
    package init(_ migrations: [any DataMigration]) throws(DataMigrationCatalogError) {
        var byID: [DataMigrationJobID: any DataMigration] = [:]
        for migration in migrations {
            guard byID.updateValue(migration, forKey: type(of: migration).id) == nil else {
                throw .duplicateJob(type(of: migration).id)
            }
        }
        self.migrations = byID
    }

    /// A catalog without migrations.
    package static let empty = DataMigrationCatalog(validated: [:])

    /// The migration registered for `id`.
    package func migration(_ id: DataMigrationJobID) -> DataMigrationRegistration {
        migrations[id].map(DataMigrationRegistration.registered) ?? .unregistered
    }

    private init(validated migrations: [DataMigrationJobID: any DataMigration]) {
        self.migrations = migrations
    }
}

/// Whether the build registers a data migration.
package enum DataMigrationRegistration: Sendable {
    /// The migration.
    case registered(any DataMigration)
    /// The build has no migration with that identifier.
    case unregistered
}

/// Why a data migration catalog was refused.
package enum DataMigrationCatalogError: Error, Sendable, Equatable {
    /// Two migrations share an identifier.
    case duplicateJob(DataMigrationJobID)
}

/// Why counts were refused as a `MigrationFraction`.
package enum MigrationFractionError: Error, Sendable, Equatable {
    /// The processed count is below zero.
    case negativeProcessed(Int64)
    /// The estimate is below zero.
    case negativeTotal(Int64)
}
