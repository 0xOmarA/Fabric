package import FabricCore

/// Thread history still to reconcile. An older store already has the information needed to find this work in its
/// summaries, order and room continuity counters, even when it finished downloading the room's main timeline.
package struct ThreadHistoryWork: Sendable, Hashable {
    package let room: RoomId
    package let root: EventId

    package init(room: RoomId, root: EventId) {
        self.room = room
        self.root = root
    }

    package static func pending(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [ThreadHistoryWork] {
        try snapshot.query(ThreadHistoryWorkQuery.pending, nil).map(\.work)
    }

    /// Missing order alone doesn't limit search. Flag unfinished threads only where a bundle describes replies the
    /// store lacks, or room history never placed the root and so can't vouch for the thread's complete history.
    package static func incompleteSearchRooms(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Set<RoomId> {
        Set(try snapshot.query(ThreadHistoryWorkQuery.pending, nil).lazy.filter(\.mayNeedMessages).map(\.work.room))
    }

    package static func hasIncompleteSearch(in room: RoomNid, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try snapshot.query(ThreadHistoryWorkQuery.pending, room).contains(where: \.mayNeedMessages)
    }
}

private struct ThreadHistoryWorkRow: SQLRowDecodable {
    let work: ThreadHistoryWork
    let mayNeedMessages: Bool

    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            work = try ThreadHistoryWork(room: RoomId(row.text(0)), root: EventId(row.text(1)))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        mayNeedMessages = try row.int64(2) != 0
    }
}

/// A scan of the thread summaries and open gaps, independent of the number of messages stored in a room.
private enum ThreadHistoryWorkQuery: StoreQuery {
    case pending

    typealias Bindings = RoomNid?
    typealias Row = ThreadHistoryWorkRow

    var module: SchemaModuleID { .sync }

    var sql: StaticString {
        """
        WITH joined_rooms(room_nid) AS (
            SELECT ?1 WHERE ?1 IS NOT NULL
            UNION ALL
            SELECT room_nid FROM room_meta WHERE ?1 IS NULL AND own_membership = 1
        )
        SELECT r.room_id, f.event_id,
               COALESCE(s.server_count, 0) > s.reply_count OR NOT EXISTS (
                   SELECT 1 FROM timeline_item AS i JOIN timeline_sequence AS seq ON seq.sequence_id = i.sequence_id
                   WHERE i.event_nid = s.root_nid AND seq.room_nid = s.room_nid AND seq.role = 1
               )
        FROM joined_rooms AS j CROSS JOIN thread_summary AS s ON s.room_nid = j.room_nid
        JOIN event_ref AS f ON f.event_nid = s.root_nid AND f.room_nid = s.room_nid
        JOIN room_meta AS m ON m.room_nid = s.room_nid AND m.own_membership = 1
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        LEFT JOIN thread_state AS t ON t.root_nid = s.root_nid
        LEFT JOIN (SELECT DISTINCT root_nid FROM thread_gap) AS g ON g.root_nid = s.root_nid
        WHERE EXISTS (SELECT 1 FROM sync_position WHERE id = 1 AND stream_phase = 2)
          AND (t.root_nid IS NULL OR t.room_gap_seq <> m.live_gap_seq OR g.root_nid IS NOT NULL)
          AND NOT EXISTS (
              SELECT 1 FROM timeline_sequence AS seq JOIN timeline_gap AS evicted ON evicted.sequence_id = seq.sequence_id
              WHERE seq.room_nid = s.room_nid AND seq.role = 1 AND evicted.cause = 6
          )
        ORDER BY s.activity_commit DESC, s.root_nid DESC
        """
    }
}
