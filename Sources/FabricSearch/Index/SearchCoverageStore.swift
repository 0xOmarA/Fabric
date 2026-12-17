internal import FabricCore
package import FabricStore
internal import os

/// Where one counted event stands in the index; every counted event has exactly one row in `search_doc` or
/// `search_pending` (DC 14.4).
///
/// An unindexable event (malformed, no text) is a document with an empty hint, so its
/// standing is stored like every other and the coverage counters can be maintained by exact deltas: the old
/// standing is always readable from the rows, even after the event row is gone.
enum SearchStanding: Sendable, Equatable {
    /// Not a message the index covers (state, edit, redacted, another type, evicted).
    case notCounted
    /// A document with a recovery hint.
    case indexed
    /// A document with empty text: malformed or without text.
    case unindexable
    /// Queued for the back-fill job (`overBudget` or `retry`).
    case pending
    /// Queued until its plaintext exists (`awaitingPlaintext`).
    case waitingForKeys
}

/// The four coverage counters of one room.
struct CoverageCounts: Sendable, Equatable {
    /// Documents with text.
    var indexed: Int64
    /// Rows the back-fill job will index.
    var pending: Int64
    /// Rows waiting for keys.
    var undecryptable: Int64
    /// Documents without text.
    var unindexable: Int64

    /// All zero.
    static let zero = CoverageCounts(indexed: 0, pending: 0, undecryptable: 0, unindexable: 0)

    /// Adds `step` (plus or minus one) to the counter of `standing`.
    mutating func add(_ standing: SearchStanding, _ step: Int64) {
        switch standing {
        case .notCounted: return
        case .indexed: indexed = indexed &+ step
        case .unindexable: unindexable = unindexable &+ step
        case .pending: pending = pending &+ step
        case .waitingForKeys: undecryptable = undecryptable &+ step
        }
    }

    /// The counters after applying `delta`, each floored at zero; a negative result means the stored counters
    /// drifted from the rows, which the projection audit repairs, so it is logged and never stored.
    func applying(_ delta: CoverageCounts) -> CoverageCounts {
        let sum = CoverageCounts(
            indexed: indexed &+ delta.indexed, pending: pending &+ delta.pending,
            undecryptable: undecryptable &+ delta.undecryptable, unindexable: unindexable &+ delta.unindexable)
        guard sum.indexed >= 0, sum.pending >= 0, sum.undecryptable >= 0, sum.unindexable >= 0 else {
            Log.search.fault("search coverage counters went negative; the projection audit will rebuild them")
            return CoverageCounts(
                indexed: max(0, sum.indexed), pending: max(0, sum.pending), undecryptable: max(0, sum.undecryptable),
                unindexable: max(0, sum.unindexable))
        }
        return sum
    }
}

/// One stored `search_coverage` row.
struct StoredCoverage: SQLRowDecodable, Sendable, Equatable {
    let room: RoomNid
    /// The counters.
    let counts: CoverageCounts
    /// How far history reaches.
    let reach: HistoryReach

    init(room: RoomNid, counts: CoverageCounts, reach: HistoryReach) {
        self.room = room
        self.counts = counts
        self.reach = reach
    }

    /// Decodes `room_nid, indexed, pending, undecryptable, unindexable, reaches_start`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            room = try RoomNid(try row.int64(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        counts = CoverageCounts(
            indexed: try row.int64(1), pending: try row.int64(2), undecryptable: try row.int64(3), unindexable: try row.int64(4))
        reach = try row.code(HistoryReach.self, 5)
    }

    /// The public coverage value.
    var coverage: SearchCoverage {
        SearchCoverage(
            history: reach, waitingForKeys: Int(clamping: counts.undecryptable), indexing: Int(clamping: counts.pending),
            unindexable: Int(clamping: counts.unindexable))
    }
}

/// The rooms covered by the search index.
enum SearchCoverageSQL {
    /// Reads coverage rows.
    /// Once per room a transaction touches.
    /// The row of one room.
    static let byRoom: some StoreQuery<RoomNid, StoredCoverage> = SearchModule.query(
        "SELECT room_nid, indexed, pending, undecryptable, unindexable, reaches_start FROM search_coverage WHERE room_nid = ?"
    )

    /// Reads every coverage row (account-scoped queries).
    /// Every room.
    static let all: some StoreQuery<NoBindings, StoredCoverage> = SearchModule.query(
        "SELECT room_nid, indexed, pending, undecryptable, unindexable, reaches_start FROM search_coverage ORDER BY room_nid"
    )

    /// Writes one room's coverage row with absolute values.
    /// Insert or replace.
    /// room, indexed, pending, undecryptable, unindexable, reach, commit.
    static let upsert: some StoreStatement<Parameters<RoomNid, Int64, Int64, Int64, Int64, HistoryReach, Int64>> = SearchModule.statement(
        """
        INSERT INTO search_coverage (room_nid, indexed, pending, undecryptable, unindexable, reaches_start, updated_commit)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
        ON CONFLICT (room_nid) DO UPDATE SET indexed = ?2, pending = ?3, undecryptable = ?4, unindexable = ?5,
          reaches_start = ?6, updated_commit = ?7
        """
    )

    /// Even when the number of documents stays the same, an edit invalidates older recovery ranges.
    static let touch: some StoreStatement<Parameters<RoomNid, Int64>> = SearchModule.statement(
        "UPDATE search_coverage SET updated_commit = ?2 WHERE room_nid = ?1 AND updated_commit < ?2"
    )

    /// Deletes one room's coverage row (rebuild of a room with nothing left).
    static let delete: some StoreStatement<RoomNid> = SearchModule.statement("DELETE FROM search_coverage WHERE room_nid = ?")
}

/// Reads the commit this transaction will become (`commit_seq + 1`), for `updated_commit`.
/// The core counter, read by the search module.
/// Once per transaction that touches the index.
package enum PendingCommitQuery: StoreQuery, SearchStatement {
    case next

    /// No parameters.
    package typealias Bindings = NoBindings
    package typealias Row = Int64

    /// The SQL; the writer advances `commit_seq` by one when this transaction commits.
    package var sql: StaticString { "SELECT commit_seq + 1 FROM store_meta WHERE id = 1" }
}

/// Applies coverage deltas and reach changes at the end of a transaction's index work (DC 14.4 "Coverage":
/// counters change in the same transaction as the rows they count).
enum CoverageUpdate {
    /// Adds `deltas` to each room's counters, recomputes the reach of every room in `deltas` or `reachRooms`,
    /// and marks `searchCoverage` at each room whose row changed.
    static func apply(
        _ deltas: [RoomNid: CoverageCounts], reachRooms: Set<RoomNid>, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let rooms = Set(deltas.keys).union(reachRooms)
        guard !rooms.isEmpty else {
            return
        }
        let commit = try txn.query(PendingCommitQuery.next, NoBindings()).first ?? 0
        for room in rooms.sorted() {
            let stored = try txn.query(SearchCoverageSQL.byRoom, room).first
            let counts = (stored?.counts ?? .zero).applying(deltas[room] ?? .zero)
            let reach = try txn.query(EventSQL.topItem, room).first?.reach ?? .gapsRemain
            let updated = StoredCoverage(room: room, counts: counts, reach: reach)
            if updated != stored {
                try write(updated, commit: commit, in: &txn)
            } else if deltas[room] != nil {
                try txn.execute(SearchCoverageSQL.touch, Parameters(room, commit), effect: .bookkeeping)
            }
        }
    }

    /// Writes one row and marks `searchCoverage` at its room.
    static func write(_ row: StoredCoverage, commit: Int64, in txn: inout WriteTransaction) throws(StoreFailure) {
        let scopes: Set<DirtyScope> =
            switch try txn.identifier(of: row.room) {
            case .interned(let id): [.room(id)]
            case .notInterned: [.account]
            }
        try txn.execute(
            SearchCoverageSQL.upsert,
            Parameters(
                row.room, row.counts.indexed, row.counts.pending, row.counts.undecryptable, row.counts.unindexable, row.reach,
                commit),
            effect: .changes([.searchCoverage: scopes]))
    }
}
