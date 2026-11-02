import CryptoKit
import FabricCore
import FabricStore
import FabricSync
import FabricWork
import Foundation

/// The `ledger` module as an older build created it: one table at version 1.
enum LedgerV1Module: SchemaModule {
    /// `ledger`.
    static let id = SchemaModuleID("ledger")
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The entries table.
    static let creation: [StaticString] = [
        "CREATE TABLE ledger_entry (id INTEGER PRIMARY KEY, amount INTEGER NOT NULL) STRICT"
    ]
    /// No steps.
    static let steps: [MigrationStep] = []
}

/// The `ledger` module of a newer build: version 4, reached from version 1 by three steps.
enum LedgerV4Module: SchemaModule {
    /// `ledger`.
    static let id = SchemaModuleID("ledger")
    /// Version 4.
    static let currentVersion = Versions.four
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The tables at version 4.
    static let creation: [StaticString] = [
        "CREATE TABLE ledger_entry (id INTEGER PRIMARY KEY, amount INTEGER NOT NULL, memo TEXT NOT NULL DEFAULT '') STRICT",
        "CREATE TABLE ledger_total (id INTEGER PRIMARY KEY CHECK (id = 1), total INTEGER NOT NULL) STRICT",
        "CREATE INDEX ledger_entry_amount ON ledger_entry (amount)",
    ]
    /// Version 1 to 2 adds a column, 2 to 3 adds and fills the totals table, 3 to 4 adds an index.
    static let steps: [MigrationStep] = [
        MigrationStep(
            from: .first, statements: ["ALTER TABLE ledger_entry ADD COLUMN memo TEXT NOT NULL DEFAULT ''"],
            followUp: .schemaOnly),
        MigrationStep(
            from: Versions.two,
            statements: [
                "CREATE TABLE ledger_total (id INTEGER PRIMARY KEY CHECK (id = 1), total INTEGER NOT NULL) STRICT",
                "INSERT INTO ledger_total (id, total) SELECT 1, coalesce(sum(amount), 0) FROM ledger_entry",
            ], followUp: .schemaOnly),
        MigrationStep(
            from: Versions.three, statements: ["CREATE INDEX ledger_entry_amount ON ledger_entry (amount)"],
            followUp: .schemaOnly),
    ]
}

/// The `digest` module before its data migration: an empty marker table at version 1.
enum DigestV1Module: SchemaModule {
    /// `digest`.
    static let id = SchemaModuleID("digest")
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// A marker table.
    static let creation: [StaticString] = ["CREATE TABLE digest_marker (id INTEGER PRIMARY KEY) STRICT"]
    /// No steps.
    static let steps: [MigrationStep] = []
}

/// The `digest` module at version 2: a step adds `event_digest`, which the `eventDigest` data job fills
/// with the SHA-256 of every stored event's raw bytes.
enum DigestV2Module: SchemaModule {
    /// `digest`.
    static let id = SchemaModuleID("digest")
    /// Version 2.
    static let currentVersion = Versions.two
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The tables at version 2.
    static let creation: [StaticString] = [
        "CREATE TABLE digest_marker (id INTEGER PRIMARY KEY) STRICT",
        "CREATE TABLE event_digest (event_nid INTEGER PRIMARY KEY, digest BLOB NOT NULL) STRICT",
    ]
    /// The step that starts the data job.
    static let steps: [MigrationStep] = [
        MigrationStep(
            from: .first,
            statements: ["CREATE TABLE event_digest (event_nid INTEGER PRIMARY KEY, digest BLOB NOT NULL) STRICT"],
            followUp: .dataJob(EventDigestBackfill.id))
    ]
}

/// Fills `event_digest` from `event`, `chunkSize` events per chunk (500 unless given) in `event_nid` order.
struct EventDigestBackfill: DataMigration {
    /// `eventDigest`.
    static let id = DataMigrationJobID("eventDigest")
    /// Search waits for it, as a job over message rows would.
    static let readiness = DataJobReadiness.consumersWait([.search])

    /// Events per chunk: a crash matrix takes small chunks, so a store of a thousand events has a dozen of them.
    let chunkSize: Int64

    /// The migration with chunks of `chunkSize` events.
    init(chunkSize: Int64 = 500) {
        self.chunkSize = chunkSize
    }

    /// The number of stored events.
    func estimateTotal(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        try txn.query(DigestQuery.eventCount, NoBindings()).first ?? 0
    }

    /// Digests the next events after the cursor.
    func migrateChunk(after cursor: MigrationCursor, in txn: inout WriteTransaction) throws(StoreFailure)
        -> DataMigrationChunk
    {
        let after: Int64 =
            switch cursor.key {
            case .after(let key): key
            case .beforeFirst, .notAKey: 0
            }
        let events = try txn.query(DigestEventsQuery.after, Parameters(after, chunkSize))
        for event in events {
            try txn.execute(
                DigestInsert.digest, Parameters(event.nid, Array(SHA256.hash(data: Data(event.raw)))),
                effect: .bookkeeping)
        }
        guard let last = events.last, Int64(events.count) == chunkSize else {
            return .finished(processed: Int64(events.count))
        }
        return .advanced(to: MigrationCursor(after: last.nid), processed: Int64(events.count))
    }
}

/// Fixed schema versions.
enum Versions {
    /// Version 2.
    static let two = try! SchemaVersion(2)
    /// Version 3.
    static let three = try! SchemaVersion(3)
    /// Version 4.
    static let four = try! SchemaVersion(4)
}

/// Counts and reads the digest job's inputs and outputs.
enum DigestQuery: StoreQuery {
    /// The number of events.
    case eventCount
    /// The number of digests.
    case digestCount

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .eventCount: "SELECT count(*) FROM event"
        case .digestCount: "SELECT count(*) FROM event_digest"
        }
    }

    /// The test module.
    var module: SchemaModuleID { DigestV2Module.id }
}

/// Every digest in event order.
enum DigestRowsQuery: StoreQuery {
    /// The rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = DigestRow

    /// The SQL.
    var sql: StaticString { "SELECT event_nid, digest FROM event_digest ORDER BY event_nid" }
    /// The test module.
    var module: SchemaModuleID { DigestV2Module.id }
}

/// One digest row.
struct DigestRow: SQLRowDecodable, Sendable, Hashable {
    /// The event.
    let nid: Int64
    /// Its digest.
    let digest: [UInt8]

    /// Decodes `event_nid, digest`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        nid = try row.int64(0)
        digest = try row.blob(1)
    }
}

/// The events after a key.
enum DigestEventsQuery: StoreQuery {
    /// Up to a limit of events after a key.
    case after

    /// The key and the limit.
    typealias Bindings = Parameters<Int64, Int64>
    /// One event.
    typealias Row = RawEventRow

    /// The SQL.
    var sql: StaticString { "SELECT event_nid, raw FROM event WHERE event_nid > ? ORDER BY event_nid LIMIT ?" }
    /// The sync module.
    var module: SchemaModuleID { SyncModule.id }
}

/// One event's integer and raw bytes.
struct RawEventRow: SQLRowDecodable, Sendable {
    /// The event.
    let nid: Int64
    /// Its raw bytes.
    let raw: [UInt8]

    /// Decodes `event_nid, raw`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        nid = try row.int64(0)
        raw = try row.blob(1)
    }
}

/// Inserts one digest.
enum DigestInsert: StoreStatement {
    /// The insert.
    case digest

    /// The event and its digest.
    typealias Bindings = Parameters<Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString { "INSERT INTO event_digest (event_nid, digest) VALUES (?, ?)" }
    /// The test module.
    var module: SchemaModuleID { DigestV2Module.id }
}

/// Ledger reads and writes.
enum LedgerStatement: StoreStatement {
    /// Inserts an entry.
    case insert

    /// The amount.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "INSERT INTO ledger_entry (amount) VALUES (?)" }
    /// The test module.
    var module: SchemaModuleID { LedgerV1Module.id }
}

/// The ledger's total, as the version-3 step computed it.
enum LedgerTotalQuery: StoreQuery {
    /// The total.
    case total

    /// No parameters.
    typealias Bindings = NoBindings
    /// The total.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT total FROM ledger_total WHERE id = 1" }
    /// The test module.
    var module: SchemaModuleID { LedgerV4Module.id }
}

/// The module versions a store's catalog records.
enum CatalogVersionQuery: StoreQuery {
    /// The version of one module.
    case version

    /// The module identifier.
    typealias Bindings = String
    /// The version.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT version FROM schema_module WHERE module = ?" }
    /// The catalog.
    var module: SchemaModuleID { SchemaModuleID("catalog") }
}

/// The indexes of the ledger table.
enum LedgerIndexQuery: StoreQuery {
    /// Index names.
    case names

    /// No parameters.
    typealias Bindings = NoBindings
    /// The name.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT name FROM sqlite_schema WHERE type = 'index' AND tbl_name = 'ledger_entry' AND sql IS NOT NULL"
    }
    /// The catalog.
    var module: SchemaModuleID { SchemaModuleID("catalog") }
}

/// The module sets the migration scenarios use.
enum MigrationScenarioModules {
    /// The ledger store as the newer build sees it.
    static func ledgerV4() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore([LedgerV4Module.self])
    }

    /// The ledger store as the older build created it.
    static func ledgerV1() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore([LedgerV1Module.self])
    }

    /// DC's modules with the digest module at version 2.
    static func digestV2() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [DigestV2Module.self])
    }

    /// DC's modules with the digest module at version 1.
    static func digestV1() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [DigestV1Module.self])
    }

    /// The data migrations of the digest scenario, its chunks of `chunkSize` events.
    static func digestMigrations(chunkSize: Int64 = 500) throws -> DataMigrationCatalog {
        try DataMigrationCatalog([EventDigestBackfill(chunkSize: chunkSize)])
    }

    /// The deferred jobs of the digest scenario, its chunks of `chunkSize` events.
    static func digestJobs(chunkSize: Int64 = 500) throws -> DeferredJobRegistry {
        var jobs = DeferredJobRegistry()
        try jobs.register(DataMigrationJob(EventDigestBackfill(chunkSize: chunkSize)))
        return jobs
    }
}
