import FabricCore
import FabricStore

/// What the index tables hold, read directly so tests check rows, not only query answers.
struct IndexRows: Sendable, Equatable {
    /// `search_doc` rows.
    let documents: Int64
    /// `search_pending` rows by reason code.
    let pending: [Int64: Int64]
    /// One room's counters: indexed, pending, undecryptable, unindexable, reach; nil without a row.
    let coverage: CoverageRow?

    /// The rows of `store`, with `room`'s counters.
    static func read(_ store: SearchStore, room: RoomId) async throws -> IndexRows {
        try await store.read { snapshot throws(StoreFailure) in
            let documents = try snapshot.query(RowCountQuery.documents, NoBindings()).first ?? 0
            var pending: [Int64: Int64] = [:]
            for row in try snapshot.query(PendingCountQuery.byReason, NoBindings()) {
                pending[row.reason] = row.count
            }
            let coverage: CoverageRow?
            switch try snapshot.lookup(room) {
            case .interned(let nid): coverage = try snapshot.query(CoverageRowQuery.ofRoom, nid).first
            case .notInterned: coverage = nil
            }
            return IndexRows(documents: documents, pending: pending, coverage: coverage)
        }
    }
}

/// One `search_coverage` row.
struct CoverageRow: SQLRowDecodable, Sendable, Equatable {
    /// Documents with text.
    let indexed: Int64
    /// Queued for the job.
    let pending: Int64
    /// Waiting for keys.
    let undecryptable: Int64
    /// Documents without text.
    let unindexable: Int64
    /// `HistoryReach` code.
    let reach: Int64

    /// A row from its values.
    init(indexed: Int64, pending: Int64, undecryptable: Int64, unindexable: Int64, reach: Int64) {
        self.indexed = indexed
        self.pending = pending
        self.undecryptable = undecryptable
        self.unindexable = unindexable
        self.reach = reach
    }

    /// Decodes the five columns.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        indexed = try row.int64(0)
        pending = try row.int64(1)
        undecryptable = try row.int64(2)
        unindexable = try row.int64(3)
        reach = try row.int64(4)
    }
}

/// Reads one room's coverage row.
enum CoverageRowQuery: StoreQuery {
    /// By room.
    case ofRoom
    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = CoverageRow
    /// The SQL.
    var sql: StaticString {
        "SELECT indexed, pending, undecryptable, unindexable, reaches_start FROM search_coverage WHERE room_nid = ?"
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Counts rows.
enum RowCountQuery: StoreQuery {
    /// `search_doc` rows.
    case documents
    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64
    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM search_doc" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// One reason's pending count.
struct PendingCount: SQLRowDecodable, Sendable {
    /// The reason code.
    let reason: Int64
    /// Its rows.
    let count: Int64

    /// Decodes `reason, count(*)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        reason = try row.int64(0)
        count = try row.int64(1)
    }
}

/// Counts pending rows by reason.
enum PendingCountQuery: StoreQuery {
    /// Grouped.
    case byReason
    /// No parameters.
    typealias Bindings = NoBindings
    /// The counts.
    typealias Row = PendingCount
    /// The SQL.
    var sql: StaticString { "SELECT reason, count(*) FROM search_pending GROUP BY reason ORDER BY reason" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Counts the `search_fts` rows an FTS5 query matches as it is written: a plain word matches only an index that holds the
/// word itself rather than its blind token.
enum PlainMatchQuery: StoreQuery {
    /// One FTS5 query string.
    case count
    /// The query.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64
    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM search_fts WHERE search_fts MATCH ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
}
