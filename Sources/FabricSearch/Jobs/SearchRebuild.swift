internal import FabricCore
internal import FabricStore
internal import os

/// The local rebuilds of the search index (DC 14.8): nothing is fetched, the event store is the source. The
/// diagnostic `integrity-check` runs inside a savepoint, so a damaged index's failure rolls back only that
/// statement and the rebuild goes on; a room rebuild degrades to pending rows on damage (`rebuildRoom`).
enum SearchRebuild {
    /// Rebuilds the whole index in one transaction (a failed verification sample, or `SQLITE_CORRUPT_VTAB` from
    /// any search statement, D15): runs FTS5's full `integrity-check` as a diagnostic, empties the FTS5 table
    /// with `delete-all` (`rebuild` is refused on contentless tables, D15), deletes every document and pending
    /// row, queues every candidate event as `search_pending(retry)` for the `searchIndex` job, and resets the
    /// coverage counters to match, marking `searchCoverage` at account scope. Queries meanwhile report the
    /// `indexing` count (C95, S11).
    static func rebuildAll(in txn: inout WriteTransaction) throws(StoreFailure) {
        do throws(StoreFailure) {
            try txn.isolated(.account) { inner throws(StoreFailure) in
                try inner.execute(IndexMaintenance.integrityCheck, NoBindings(), effect: .bookkeeping)
            }
            Log.search.error("search index rebuild requested; FTS5 integrity-check found no damage")
        } catch {
            Log.search.error("search index rebuild: FTS5 integrity-check failed (\(error.name.caseName, privacy: .public))")
        }
        try txn.execute(IndexMaintenance.deleteAll, NoBindings(), effect: .bookkeeping)
        try txn.execute(RebuildStatement.deleteDocuments, NoBindings(), effect: .bookkeeping)
        try txn.execute(RebuildStatement.deletePending, NoBindings(), effect: .bookkeeping)
        try txn.execute(RebuildStatement.queueCandidates, NoBindings(), effect: .bookkeeping)
        try txn.execute(RebuildStatement.deleteCoverage, NoBindings(), effect: .bookkeeping)
        let commit = try txn.query(PendingCommitQuery.next, NoBindings()).first ?? 0
        try txn.execute(RebuildCoverageStatement.countCoverage, commit, effect: .changes([.searchCoverage: [.account]]))
    }

    /// Rebuilds one room in the writer's transaction (repair and the audit): its documents, FTS5 rows and pending
    /// rows are removed, then every candidate event is classified and written as a fresh event would be, with
    /// indexable ones queued as `search_pending(retry)` for the job, and the coverage row is recomputed from zero.
    ///
    /// The rewrite runs inside a savepoint. When a statement on `search_fts` fails with `SQLITE_CORRUPT_VTAB`
    /// (D15), the savepoint rolls back, the room is rewritten again without touching FTS5 (its documents' FTS5
    /// rows are left for the full rebuild's `delete-all`), and the message-index rebuild is requested in this
    /// transaction. So a damaged index degrades search only: the room repair that called this still commits and
    /// clears its room's health, and an audit repair goes on to the projections after this one.
    static func rebuildRoom(_ room: RoomNid, id: RoomId, classifier: SearchClassifier, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        do throws(StoreFailure) {
            try txn.isolated(.room(id)) { inner throws(StoreFailure) in
                try rewriteRoom(room, id: id, classifier: classifier, fullText: .intact, in: &inner)
            }
        } catch .corruptProjection(SearchIndex.name) {
            Log.search.error("search index damaged while rebuilding a room; its events left pending and a rebuild requested")
            try rewriteRoom(room, id: id, classifier: classifier, fullText: .damaged, in: &txn)
            try SearchVerificationJob.requestRebuild(of: .messageIndex, in: &txn)
        }
    }

    /// Removes `room`'s rows and writes every candidate event again as `search_pending(retry)` (or its document,
    /// for an unindexable event), recomputing the coverage row; with `fullText` `damaged` no statement touches
    /// `search_fts`.
    private static func rewriteRoom(
        _ room: RoomNid, id: RoomId, classifier: SearchClassifier, fullText: FullTextCondition, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        for document in try txn.query(RoomDocumentsQuery.ofRoom, room) {
            let standing = try StoredStanding.read(document.event, in: txn)
            if case .document(_, true) = standing, case .intact = fullText {
                try txn.execute(IndexRowDelete.byKey, document.key.rawValue, effect: .bookkeeping)
            }
            try txn.execute(DocumentDelete.byKey, document.key.rawValue, effect: .bookkeeping)
        }
        try txn.execute(RoomPendingDelete.ofRoom, room, effect: .bookkeeping)
        try txn.execute(CoverageDelete.ofRoom, room, effect: .changes([.searchCoverage: [.room(id)]]))
        var deltas: [RoomNid: CoverageCounts] = [:]
        for event in try txn.query(RoomCandidatesQuery.ofRoom, room) {
            let classification = try classifier.classify(event, in: txn)
            try IndexTransition(event: event, container: room, old: .none, fullText: fullText).apply(
                classification, decision: .deferred(.retry), receiveLimit: ServerInstant(milliseconds: 0), deltas: &deltas, in: &txn)
        }
        try CoverageUpdate.apply(deltas, reachRooms: [room], in: &txn)
    }
}

/// FTS5's special inserts on the message index.
enum IndexMaintenance: StoreStatement {
    /// The full integrity check (diagnostic only; holds the write lock about a second per 400,000 rows, X3).
    case integrityCheck
    /// Removes every row of the contentless table (D15).
    case deleteAll
    /// One automerge step of the idle compaction (DC 14.4 "FTS merge").
    case merge

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .integrityCheck: "INSERT INTO search_fts (search_fts, rank) VALUES ('integrity-check', 0)"
        case .deleteAll: "INSERT INTO search_fts (search_fts) VALUES ('delete-all')"
        case .merge: "INSERT INTO search_fts (search_fts, rank) VALUES ('merge', 500)"
        }
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// The table-wide statements of a rebuild.
enum RebuildStatement: StoreStatement {
    /// Every document.
    case deleteDocuments
    /// Every pending row.
    case deletePending
    /// One pending row per candidate event of the store.
    case queueCandidates
    /// Every coverage row.
    case deleteCoverage

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .deleteDocuments: "DELETE FROM search_doc"
        case .deletePending: "DELETE FROM search_pending"
        case .queueCandidates:
            """
            INSERT INTO search_pending (event_nid, reason, attempts)
            SELECT event_nid, 3, 0 FROM event
            WHERE type IN ('m.room.message', 'm.sticker', 'm.poll.start', 'org.matrix.msc3381.poll.start', 'm.room.encrypted')
              AND state_key IS NULL AND timeline_entry = 2 AND redaction = 1
            """
        case .deleteCoverage: "DELETE FROM search_coverage"
        }
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Writes the coverage rows after a full rebuild: every room's queued events as `pending`, nothing else
/// counted yet, and its reach from its main sequence's top item.
enum RebuildCoverageStatement: StoreStatement {
    /// The insert.
    case countCoverage

    /// The commit.
    typealias Bindings = Int64

    /// The SQL; the reach is `HistoryReach` from the top item (boundary 1 roomStart is 2, boundary 2
    /// visibilityLimit is 3, anything else 1 gapsRemain).
    var sql: StaticString {
        """
        INSERT INTO search_coverage (room_nid, indexed, pending, undecryptable, unindexable, reaches_start, updated_commit)
        SELECT e.room_nid, 0, count(*), 0, 0,
          coalesce((SELECT CASE WHEN ti.kind = 3 THEN ti.boundary + 1 ELSE 1 END
                    FROM timeline_sequence AS s JOIN timeline_item AS ti ON ti.sequence_id = s.sequence_id
                    WHERE s.room_nid = e.room_nid AND s.role = 1 ORDER BY ti.order_key LIMIT 1), 1),
          ?
        FROM search_pending AS p JOIN event AS e ON e.event_nid = p.event_nid
        GROUP BY e.room_nid
        """
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Deletes the pending rows of one room's events.
enum RoomPendingDelete: StoreStatement {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM search_pending WHERE event_nid IN (SELECT event_nid FROM event WHERE room_nid = ?)" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// The documents of one room.
enum RoomDocumentsQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The rows.
    typealias Row = StoredDocument

    /// The SQL; `search_doc_room` holds `(room_nid, doc_id)`.
    var sql: StaticString {
        "SELECT doc_id, event_nid, room_nid, content_version, text, kind FROM search_doc WHERE room_nid = ? ORDER BY doc_id"
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// The candidate events of one room: the types of DC 14.2 (encrypted included), timeline-entered, not state,
/// not redacted.
enum RoomCandidatesQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The events.
    typealias Row = EventNid

    /// The SQL; seeks `event_room_type` once per type.
    var sql: StaticString {
        """
        SELECT event_nid FROM event
        WHERE room_nid = ? AND type IN ('m.room.message', 'm.sticker', 'm.poll.start', 'org.matrix.msc3381.poll.start', 'm.room.encrypted')
          AND state_key IS NULL AND timeline_entry = 2 AND redaction = 1
        ORDER BY event_nid
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}
