internal import FabricCore
package import FabricStore
internal import os

/// The fixture data migration of DC's data-job tests (DC 2.6, 5.5; R3-PERFORMANCE-09): the gate
/// `AgentBundleGuiTests/agentRunsDataJobToItsEndWhileOwning` and the report figure
/// `AgentBundleGuiReportTests/agentDataJobFootprintReport`. Registered only by the agent of a bundle assembled for a test
/// suite and started with `FABRIC_DATA_JOB=footprint` (`AgentLaunchOptions`), because this build releases no data
/// migration and the agent running one to its end must still be checked, and its footprint reported, on the shipped
/// code path.
///
/// It walks every stored event in `event_nid` order, `chunkSize` per chunk, reading each event's stored bytes as a
/// real transform would, and changes nothing but its own cursor, so its readiness is `consumersCorrectMeanwhile` and
/// the notification path is untouched. The test starts it as a schema step would, with a `migration_job` row.
///
/// ```swift
/// let migrations = try DataMigrationSet([SuiteFootprintMigration()])
/// ```
package struct SuiteFootprintMigration: DataMigration {
    /// `suite.footprint`.
    package static let id = DataMigrationJobID("suite.footprint")
    /// Readers see the rows unchanged at every chunk boundary.
    package static let readiness = DataJobReadiness.consumersCorrectMeanwhile
    /// Events per chunk: well inside the 50 ms chunk bound with the agent's cache sizes (DC 2.6).
    package static let chunkSize: Int64 = 200

    /// The migration.
    package init() {}

    /// The number of stored events.
    package func estimateTotal(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        try txn.query(SuiteFootprintQuery.eventCount, NoBindings()).first ?? 0
    }

    /// Reads the next `chunkSize` events after `cursor`; finishes with the first chunk that comes back short.
    package func migrateChunk(after cursor: MigrationCursor, in txn: inout WriteTransaction) throws(StoreFailure) -> DataMigrationChunk {
        let after: Int64 =
            switch cursor.key {
            case .after(let key): key
            case .beforeFirst, .notAKey: 0
            }
        let events = try txn.query(SuiteFootprintEvents.after, Parameters(after, Self.chunkSize))
        let bytes = events.reduce(0) { $0 + $1.raw.count }
        Log.migration.debug("suite footprint chunk read \(events.count, privacy: .public) events, \(bytes, privacy: .public) bytes")
        guard let last = events.last, Int64(events.count) == Self.chunkSize else {
            return .finished(processed: Int64(events.count))
        }
        return .advanced(to: MigrationCursor(after: last.nid), processed: Int64(events.count))
    }
}

/// The number of stored events.
private enum SuiteFootprintQuery: StoreQuery {
    /// The count.
    case eventCount

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM event" }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// The events after a key, in key order, up to a limit.
private enum SuiteFootprintEvents: StoreQuery {
    /// The chunk's events.
    case after

    /// The key and the limit.
    typealias Bindings = Parameters<Int64, Int64>
    /// One event.
    typealias Row = SuiteFootprintEvent

    /// The SQL.
    var sql: StaticString { "SELECT event_nid, raw FROM event WHERE event_nid > ? ORDER BY event_nid LIMIT ?" }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// One event's key and stored bytes.
private struct SuiteFootprintEvent: SQLRowDecodable, Sendable {
    /// `event_nid`.
    let nid: Int64
    /// `raw`.
    let raw: [UInt8]

    /// Decodes `event_nid, raw`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        nid = try row.int64(0)
        raw = try row.blob(1)
    }
}
