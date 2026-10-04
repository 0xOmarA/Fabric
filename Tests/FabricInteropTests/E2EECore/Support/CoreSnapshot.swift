import FabricCore
import FabricE2EE
import FabricStore
import FabricWork

/// The crypto tables and intents of a store, reduced to what an idempotency check compares.
struct CoreSnapshot: Sendable, Equatable, SQLRowDecodable {
    /// Olm sessions.
    let olmSessions: Int64
    /// The sum of the Olm sessions' row versions: any state write changes it.
    let olmVersions: Int64
    /// Inbound Megolm sessions.
    let inboundSessions: Int64
    /// The sum of their row versions.
    let inboundVersions: Int64
    /// One-time and fallback keys.
    let preKeys: Int64
    /// Re-delivery digests.
    let seenDigests: Int64
    /// Tracked users.
    let trackedUsers: Int64
    /// Incoming requests by state: open, cancelled.
    let openRequests: Int64
    /// Cancelled incoming requests.
    let cancelledRequests: Int64

    /// Decodes the probe's columns.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        olmSessions = try row.int64(0)
        olmVersions = try row.int64(1)
        inboundSessions = try row.int64(2)
        inboundVersions = try row.int64(3)
        preKeys = try row.int64(4)
        seenDigests = try row.int64(5)
        trackedUsers = try row.int64(6)
        openRequests = try row.int64(7)
        cancelledRequests = try row.int64(8)
    }

    /// The snapshot of `device`'s store, with its intent count.
    static func of(_ device: CoreDevice) async throws -> StoreCounts {
        try await device.read { txn throws(StoreFailure) in
            guard let tables = try txn.query(CoreSnapshotProbe.tables, NoBindings()).first,
                let intents = try txn.query(CoreIntentCount.all, NoBindings()).first
            else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no counts"))
            }
            return StoreCounts(tables: tables, intents: intents)
        }
    }
}

/// The crypto tables with the intent count.
struct StoreCounts: Sendable, Equatable {
    /// The crypto tables.
    let tables: CoreSnapshot
    /// Every intent row.
    let intents: Int64
}

/// Counts the crypto tables.
private enum CoreSnapshotProbe: StoreQuery {
    /// One row of counts.
    case tables

    /// No parameters.
    typealias Bindings = NoBindings
    /// The counts.
    typealias Row = CoreSnapshot

    /// The SQL.
    var sql: StaticString {
        """
        SELECT (SELECT count(*) FROM olm_session), (SELECT coalesce(sum(row_version), 0) FROM olm_session),
               (SELECT count(*) FROM inbound_megolm), (SELECT coalesce(sum(row_version), 0) FROM inbound_megolm),
               (SELECT count(*) FROM prekey), (SELECT count(*) FROM olm_seen), (SELECT count(*) FROM tracked_user),
               (SELECT count(*) FROM incoming_request WHERE state = 1), (SELECT count(*) FROM incoming_request WHERE state = 4)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Counts intents.
private enum CoreIntentCount: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM intent" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
