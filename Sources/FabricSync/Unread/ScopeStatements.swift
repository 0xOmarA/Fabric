internal import FabricStore

// The reads behind read positions and counts (DC 11.3): a room's main sequence newest first, a thread's placed
// events newest first, the room's gaps, the user's own receipts and the item of one event.

/// The newest items of a main sequence, with the event each event item holds.
/// Runs per scanned scope and per batch (the tail check).
enum MainItemsNewestQuery: StoreQuery, SyncStatement, HotStatement {
    /// The newest items.
    case page

    /// The sequence.
    typealias Bindings = SequenceID
    /// One item.
    typealias Row = ScopeItemRow

    /// Rows per page, as in the SQL (a bound `LIMIT` makes SQLite re-prepare the statement at every rebinding).
    static let pageSize = 128

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.order_key, ti.kind, ti.gap_id, ti.inserted_commit, e.event_nid, e.sender_nid, e.type,
               e.state_key IS NOT NULL, e.redaction, e.raw, et.thread, et.root_nid, e.decode
        FROM timeline_item AS ti
        LEFT JOIN event AS e ON e.event_nid = ti.event_nid
        LEFT JOIN event_thread AS et ON et.event_nid = ti.event_nid
        WHERE ti.sequence_id = ?1 ORDER BY ti.order_key DESC LIMIT 128
        """
    }
}

/// The items of a main sequence older than a key, newest first.
/// Runs per scanned page.
enum MainItemsBeforeQuery {
    /// The items just older than the key.
    /// Binds the sequence and the exclusive upper key.
    static let page: some HotQuery<Parameters<SequenceID, OrderKey>, ScopeItemRow> = SyncModule.hotQuery(
        """
        SELECT ti.order_key, ti.kind, ti.gap_id, ti.inserted_commit, e.event_nid, e.sender_nid, e.type,
               e.state_key IS NOT NULL, e.redaction, e.raw, et.thread, et.root_nid, e.decode
        FROM timeline_item AS ti
        LEFT JOIN event AS e ON e.event_nid = ti.event_nid
        LEFT JOIN event_thread AS et ON et.event_nid = ti.event_nid
        WHERE ti.sequence_id = ?1 AND ti.order_key < ?2 ORDER BY ti.order_key DESC LIMIT 128
        """
    )
}

/// The events of one thread placed in the room's main sequence, newest first.
/// Runs per scanned thread.
enum ThreadEventsNewestQuery {
    /// Every placed event of the thread.
    /// Binds the root and the main sequence.
    /// The columns match `MainItemsNewestQuery` so both decode into `ScopeItemRow`.
    static let all: some HotQuery<Parameters<EventNid, SequenceID>, ScopeItemRow> = SyncModule.hotQuery(
        """
        SELECT ti.order_key, ti.kind, ti.gap_id, ti.inserted_commit, e.event_nid, e.sender_nid, e.type,
               e.state_key IS NOT NULL, e.redaction, e.raw, et.thread, et.root_nid, e.decode
        FROM event_thread AS et
        JOIN timeline_item AS ti ON ti.event_nid = et.event_nid
        JOIN event AS e ON e.event_nid = et.event_nid
        WHERE et.root_nid = ?1 AND et.thread = 2 AND ti.sequence_id = ?2
        ORDER BY ti.order_key DESC
        """
    )
}

/// The gaps of a sequence with their keys, oldest first.
/// Runs per scanned scope.
enum SequenceGapsQuery {
    /// Every gap of the sequence.
    /// Binds the sequence.
    /// It seeks `timeline_gap_sequence`, so it reads the sequence's own gaps and never a row per stored room.
    static let all: some HotQuery<SequenceID, GapKeyRow> = SyncModule.hotQuery(
        """
        SELECT g.gap_id, ti.order_key FROM timeline_gap AS g JOIN timeline_item AS ti ON ti.gap_id = g.gap_id
        WHERE g.sequence_id = ?1 ORDER BY ti.order_key
        """
    )
}

/// The thread roots a room's summaries know (`thread_summary`, written by the relations index).
/// Runs per rebuilt room.
enum RoomThreadRootsQuery {
    /// Every root of the room.
    /// Binds the room.
    static let all: some HotQuery<RoomNid, EventNid> = SyncModule.hotQuery(
        "SELECT root_nid FROM thread_summary WHERE room_nid = ?1 ORDER BY root_nid"
    )
}

/// The roots of a room's threads the user took part in: wrote the root or a reply (`thread_summary.participated`,
/// `Participation.yes`).
/// Runs per counted room.
enum FollowedThreadRootsQuery {
    /// The roots of one room.
    /// Binds the room.
    /// `participated = 2` is `Participation.yes`.
    static let ofRoom: some HotQuery<RoomNid, EventNid> = SyncModule.hotQuery(
        "SELECT root_nid FROM thread_summary WHERE room_nid = ?1 AND participated = 2 ORDER BY root_nid"
    )
}

/// The user's own read receipts of a room.
/// Runs per read position.
enum OwnReadReceiptsQuery {
    /// `m.read` and `m.read.private` rows of every thread.
    /// Binds the room and the user.
    static let ofRoom: some HotQuery<Parameters<RoomNid, UserNid>, OwnReceiptKeyRow> = SyncModule.hotQuery(
        """
        SELECT thread, thread_root_nid, resolved_key FROM receipt
        WHERE room_nid = ?1 AND user_nid = ?2 AND receipt_type IN (1, 2)
        """
    )
}

/// The slot of one event in any sequence.
/// Runs per marked event.
enum UnreadEventSlotQuery {
    /// Binds the event.
    static let ofEvent: some HotQuery<EventNid, EventSlotRow> = SyncModule.hotQuery(
        "SELECT sequence_id, order_key, inserted_commit FROM timeline_item WHERE event_nid = ?1"
    )
}

/// The room metadata counts need: own membership and the bootstrap state.
/// Runs per dirty room.
enum UnreadRoomMetaQuery {
    /// Binds the room.
    static let ofRoom: some HotQuery<RoomNid, UnreadRoomMetaRow> = SyncModule.hotQuery(
        "SELECT own_membership, bootstrap FROM room_meta WHERE room_nid = ?1"
    )
}

/// The relation target of an event and the commit that first stored the target.
/// Runs per relation mark on a threaded event.
enum RelationParentQuery {
    /// Binds the relating event.
    /// The target with its first commit.
    static let ofEvent: some HotQuery<EventNid, RelationParentRow> = SyncModule.hotQuery(
        """
        SELECT r.target_nid, t.first_commit FROM event_relation AS r LEFT JOIN event AS t ON t.event_nid = r.target_nid
        WHERE r.relating_nid = ?1
        """
    )
}
