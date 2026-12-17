internal import FabricCore
internal import FabricStore

/// Rebuild coverage from authoritative events after damage or an audit discrepancy.
enum SearchRebuild {
    static func rebuildAll(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(RebuildStatement.deleteDocuments, NoBindings(), effect: .bookkeeping)
        try txn.execute(RebuildStatement.deletePending, NoBindings(), effect: .bookkeeping)
        try txn.execute(RebuildStatement.queueCandidates, NoBindings(), effect: .bookkeeping)
        try txn.execute(RebuildStatement.deleteCoverage, NoBindings(), effect: .bookkeeping)
        let commit = try txn.query(PendingCommitQuery.next, NoBindings()).first ?? 0
        try txn.execute(rebuildCoverageStatement, commit, effect: .changes([.searchCoverage: [.account]]))
    }

    static func rebuildRoom(_ room: RoomNid, id: RoomId, classifier: SearchClassifier, progress: SearchFileProgress?, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(roomDocumentDelete, room, effect: .bookkeeping)
        try txn.execute(roomPendingDelete, room, effect: .bookkeeping)
        try txn.execute(SearchCoverageSQL.delete, room, effect: .changes([.searchCoverage: [.room(id)]]))
        var deltas: [RoomNid: CoverageCounts] = [:]
        let commit = try txn.query(PendingCommitQuery.next, NoBindings()).first ?? 0
        for event in try txn.query(SearchRebuildSQL.candidatesByRoom, room) {
            guard let stored = try txn.query(StoredSearchEventQuery.byNid, event).first else { continue }
            if let progress, case .interned(let message) = try txn.identifier(of: event) {
                try progress.enqueue(message, in: id, stored: stored, commit: commit, txn: &txn)
            }
            let classification = try classifier.classify(event, stored: stored, content: stored.cleartext, in: txn).classification
            try IndexTransition(event: event, container: room, old: .none).apply(
                classification, decision: .deferred(.retry), receiveLimit: ServerInstant(milliseconds: 0), deltas: &deltas, in: &txn)
        }
        try CoverageUpdate.apply(deltas, reachRooms: [room], in: &txn)
    }
}

private let roomDocumentDelete: some StoreStatement<RoomNid> = SearchModule.statement("DELETE FROM search_doc WHERE room_nid = ?")

enum RebuildStatement: SearchStatement {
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
}

/// Writes the coverage rows after a full rebuild: every room's queued events as `pending`, nothing else
/// counted yet, and its reach from its main sequence's top item.
/// Binds the commit.
/// The reach is `HistoryReach` from the top item (boundary 1 roomStart is 2, boundary 2
/// visibilityLimit is 3, anything else 1 gapsRemain).
private let rebuildCoverageStatement: some StoreStatement<Int64> = SearchModule.statement(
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
)

/// Deletes the pending rows of one room's events.
private let roomPendingDelete: some StoreStatement<RoomNid> = SearchModule.statement(
    "DELETE FROM search_pending WHERE event_nid IN (SELECT event_nid FROM event WHERE room_nid = ?)"
)

/// Documents and candidates for rebuilding a room's search index.
enum SearchRebuildSQL {
    /// The coverage rows of one room.
    /// Binds the room.
    /// `search_doc_room` holds `(room_nid, doc_id)`.
    static let documentsByRoom: some StoreQuery<RoomNid, StoredDocument> = SearchModule.query(
        "SELECT doc_id, event_nid, room_nid, content_version, hint, legacy_kind FROM search_doc WHERE room_nid = ? ORDER BY doc_id"
    )

    /// The candidate events of one room: the types of DC 14.2 (encrypted included), timeline-entered, not state,
    /// not redacted.
    /// Binds the room.
    /// Seeks `event_room_type` once per type.
    static let candidatesByRoom: some StoreQuery<RoomNid, EventNid> = SyncModule.query(
        """
        SELECT event_nid FROM event
        WHERE room_nid = ? AND type IN ('m.room.message', 'm.sticker', 'm.poll.start', 'org.matrix.msc3381.poll.start', 'm.room.encrypted')
          AND state_key IS NULL AND timeline_entry = 2 AND redaction = 1
        ORDER BY event_nid
        """
    )
}
