internal import FabricStore

// The reads behind read positions and counts (DC 11.3): a room's main sequence newest first, a thread's placed
// events newest first, the room's gaps, the user's own receipts and the item of one event.

/// The newest items of a main sequence, with the event each event item holds.
enum MainItemsNewestQuery: StoreQuery {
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
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per scanned scope and per batch (the tail check).
    var heat: StatementHeat { .hot }
}

/// The items of a main sequence older than a key, newest first.
enum MainItemsBeforeQuery: StoreQuery {
    /// The items just older than the key.
    case page

    /// The sequence and the exclusive upper key.
    typealias Bindings = Parameters<SequenceID, OrderKey>
    /// One item.
    typealias Row = ScopeItemRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.order_key, ti.kind, ti.gap_id, ti.inserted_commit, e.event_nid, e.sender_nid, e.type,
               e.state_key IS NOT NULL, e.redaction, e.raw, et.thread, et.root_nid, e.decode
        FROM timeline_item AS ti
        LEFT JOIN event AS e ON e.event_nid = ti.event_nid
        LEFT JOIN event_thread AS et ON et.event_nid = ti.event_nid
        WHERE ti.sequence_id = ?1 AND ti.order_key < ?2 ORDER BY ti.order_key DESC LIMIT 128
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per scanned page.
    var heat: StatementHeat { .hot }
}

/// The events of one thread placed in the room's main sequence, newest first.
enum ThreadEventsNewestQuery: StoreQuery {
    /// Every placed event of the thread.
    case all

    /// The root and the main sequence.
    typealias Bindings = Parameters<EventNid, SequenceID>
    /// One item.
    typealias Row = ScopeItemRow

    /// The SQL; the columns match `MainItemsNewestQuery` so both decode into `ScopeItemRow`.
    var sql: StaticString {
        """
        SELECT ti.order_key, ti.kind, ti.gap_id, ti.inserted_commit, e.event_nid, e.sender_nid, e.type,
               e.state_key IS NOT NULL, e.redaction, e.raw, et.thread, et.root_nid, e.decode
        FROM event_thread AS et
        JOIN timeline_item AS ti ON ti.event_nid = et.event_nid
        JOIN event AS e ON e.event_nid = et.event_nid
        WHERE et.root_nid = ?1 AND et.thread = 2 AND ti.sequence_id = ?2
        ORDER BY ti.order_key DESC
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per scanned thread.
    var heat: StatementHeat { .hot }
}

/// The gaps of a sequence with their keys, oldest first.
enum SequenceGapsQuery: StoreQuery {
    /// Every gap of the sequence.
    case all

    /// The sequence.
    typealias Bindings = SequenceID
    /// One gap.
    typealias Row = GapKeyRow

    /// The SQL; it seeks `timeline_gap_sequence`, so it reads the sequence's own gaps and never a row per stored room.
    var sql: StaticString {
        """
        SELECT g.gap_id, ti.order_key FROM timeline_gap AS g JOIN timeline_item AS ti ON ti.gap_id = g.gap_id
        WHERE g.sequence_id = ?1 ORDER BY ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per scanned scope.
    var heat: StatementHeat { .hot }
}

/// The thread roots a room's summaries know (`thread_summary`, written by the relations index).
enum RoomThreadRootsQuery: StoreQuery {
    /// Every root of the room.
    case all

    /// The room.
    typealias Bindings = RoomNid
    /// The root.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString { "SELECT root_nid FROM thread_summary WHERE room_nid = ?1 ORDER BY root_nid" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per rebuilt room.
    var heat: StatementHeat { .hot }
}

/// The roots of a room's threads the user took part in: wrote the root or a reply (`thread_summary.participated`,
/// `Participation.yes`).
enum FollowedThreadRootsQuery: StoreQuery {
    /// The roots of one room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The root.
    typealias Row = EventNid

    /// The SQL; `participated = 2` is `Participation.yes`.
    var sql: StaticString { "SELECT root_nid FROM thread_summary WHERE room_nid = ?1 AND participated = 2 ORDER BY root_nid" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per counted room.
    var heat: StatementHeat { .hot }
}

/// The user's own read receipts of a room.
enum OwnReadReceiptsQuery: StoreQuery {
    /// `m.read` and `m.read.private` rows of every thread.
    case ofRoom

    /// The room and the user.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// One receipt.
    typealias Row = OwnReceiptKeyRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT thread, thread_root_nid, resolved_key FROM receipt
        WHERE room_nid = ?1 AND user_nid = ?2 AND receipt_type IN (1, 2)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per read position.
    var heat: StatementHeat { .hot }
}

/// The slot of one event in any sequence.
enum UnreadEventSlotQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// The slot.
    typealias Row = EventSlotRow

    /// The SQL.
    var sql: StaticString { "SELECT sequence_id, order_key, inserted_commit FROM timeline_item WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per marked event.
    var heat: StatementHeat { .hot }
}

/// The room metadata counts need: own membership and the bootstrap state.
enum UnreadRoomMetaQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The two codes.
    typealias Row = UnreadRoomMetaRow

    /// The SQL.
    var sql: StaticString { "SELECT own_membership, bootstrap FROM room_meta WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per dirty room.
    var heat: StatementHeat { .hot }
}

/// The relation target of an event and the commit that first stored the target.
enum RelationParentQuery: StoreQuery {
    /// By relating event.
    case ofEvent

    /// The relating event.
    typealias Bindings = EventNid
    /// The target with its first commit.
    typealias Row = RelationParentRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.target_nid, t.first_commit FROM event_relation AS r LEFT JOIN event AS t ON t.event_nid = r.target_nid
        WHERE r.relating_nid = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per relation mark on a threaded event.
    var heat: StatementHeat { .hot }
}
