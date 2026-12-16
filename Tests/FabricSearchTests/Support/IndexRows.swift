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
enum CoverageRowQuery {
    /// Binds the room.
    static let ofRoom: some StoreQuery<RoomNid, CoverageRow> = SearchModule.query(
        "SELECT indexed, pending, undecryptable, unindexable, reaches_start FROM search_coverage WHERE room_nid = ?"
    )
}

/// Counts rows.
enum RowCountQuery {
    /// `search_doc` rows.
    static let documents: some StoreQuery<NoBindings, Int64> = SearchModule.query("SELECT count(*) FROM search_doc")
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
enum PendingCountQuery {
    /// Grouped.
    static let byReason: some StoreQuery<NoBindings, PendingCount> = SearchModule.query(
        "SELECT reason, count(*) FROM search_pending GROUP BY reason ORDER BY reason"
    )
}

/// Counts the `search_fts` rows an FTS5 query matches as it is written: a plain word matches only an index that holds the
/// word itself rather than its blind token.
enum PlainMatchQuery {
    /// One FTS5 query string.
    static let count: some StoreQuery<String, Int64> = SearchModule.query("SELECT count(*) FROM search_fts WHERE search_fts MATCH ?")
}
