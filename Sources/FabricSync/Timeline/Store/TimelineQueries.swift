internal import FabricStore

// The reads of the timeline merge and windows over DC 3.3's `timeline_sequence`, `timeline_item` and
// `timeline_gap` tables and DC 3.2's live columns of `room_meta`; every one is an indexed point or
// neighbour lookup.

/// Reads a room's main sequence (partial unique index `timeline_sequence_main`).
/// Runs per merge.
enum MainSequenceQuery {
    /// The one main sequence of a room.
    /// Binds the room.
    static let ofRoom: some HotQuery<RoomNid, SequenceRow> = SyncModule.hotQuery(
        "SELECT sequence_id FROM timeline_sequence WHERE room_nid = ?1 AND role = 1"
    )
}

/// Reads where an item sits, by the event or gap it holds (unique indexes `timeline_item_event`, `_gap`).
/// Runs per event of a batch.
enum ItemPositionQuery: StoreQuery, SyncStatement, HotStatement {
    /// The slot of an event.
    case ofEvent
    /// The slot of a gap.
    case ofGap

    /// The event or gap rowid.
    typealias Bindings = Int64
    /// The position.
    typealias Row = SlotPosition

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .ofEvent:
            """
            SELECT ti.sequence_id, ti.order_key, ts.role FROM timeline_item AS ti
            JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id
            WHERE ti.event_nid = ?1
            """
        case .ofGap:
            """
            SELECT ti.sequence_id, ti.order_key, ts.role FROM timeline_item AS ti
            JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id
            WHERE ti.gap_id = ?1
            """
        }
    }
}

/// Reads one item next to a key, or at an end of a sequence (primary key order).
/// Runs per run of a batch.
enum NeighbourQuery: StoreQuery, SyncStatement, HotStatement {
    /// The first item after a key.
    case after
    /// The last item before a key.
    case before

    /// The sequence and the key.
    typealias Bindings = Parameters<SequenceID, OrderKey>
    /// The item.
    typealias Row = SlotItem

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .after:
            """
            SELECT sequence_id, order_key, kind, event_nid, gap_id, boundary FROM timeline_item
            WHERE sequence_id = ?1 AND order_key > ?2 ORDER BY order_key LIMIT 1
            """
        case .before:
            """
            SELECT sequence_id, order_key, kind, event_nid, gap_id, boundary FROM timeline_item
            WHERE sequence_id = ?1 AND order_key < ?2 ORDER BY order_key DESC LIMIT 1
            """
        }
    }
}

/// Reads the items at the ends of a sequence, or all of an island's items.
/// The ends are read per merge; an island's items only when it is folded, bounded by the island.
enum SequenceItemsQuery: StoreQuery, SyncStatement, HotStatement {
    /// The newest item.
    case last
    /// The oldest item.
    case first
    /// The newest event item.
    case newestEvent
    /// Every item, oldest first (islands only: O(island), DC 7.3 step 3).
    case all

    /// The sequence.
    typealias Bindings = SequenceID
    /// The items.
    typealias Row = SlotItem

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .last:
            """
            SELECT sequence_id, order_key, kind, event_nid, gap_id, boundary FROM timeline_item
            WHERE sequence_id = ?1 ORDER BY order_key DESC LIMIT 1
            """
        case .first:
            """
            SELECT sequence_id, order_key, kind, event_nid, gap_id, boundary FROM timeline_item
            WHERE sequence_id = ?1 ORDER BY order_key LIMIT 1
            """
        case .newestEvent:
            """
            SELECT sequence_id, order_key, kind, event_nid, gap_id, boundary FROM timeline_item
            WHERE sequence_id = ?1 AND kind = 1 ORDER BY order_key DESC LIMIT 1
            """
        case .all:
            """
            SELECT sequence_id, order_key, kind, event_nid, gap_id, boundary FROM timeline_item
            WHERE sequence_id = ?1 ORDER BY order_key
            """
        }
    }
}

/// Reads a gap row.
/// Runs per gap a merge touches.
enum GapRowQuery {
    /// One gap by ID.
    /// Binds the gap.
    static let byID: some HotQuery<GapID, GapRecord> = SyncModule.hotQuery(
        """
        SELECT gap_id, sequence_id, backward_token, forward_token, cause, fill, attempts, last_failure, created_commit
        FROM timeline_gap WHERE gap_id = ?1
        """
    )
}

/// Reads the timeline columns of `room_meta`.
/// Runs per merge.
enum RoomTimelineMetaQuery {
    /// Binds the room.
    static let ofRoom: some HotQuery<RoomNid, RoomTimelineMeta> = SyncModule.hotQuery(
        "SELECT membership_epoch, live_state, live_epoch FROM room_meta WHERE room_nid = ?1"
    )
}

/// The rowid the last insert on the writer connection assigned (sequence and gap rows).
enum InsertedRowQuery {
    /// `last_insert_rowid()`.
    static let lastRowID: some StoreQuery<NoBindings, RowIDValue> = SyncModule.query("SELECT last_insert_rowid()")
}

/// A one-column sequence ID row.
struct SequenceRow: SQLRowDecodable, Sendable {
    /// The sequence.
    let sequence: SequenceID

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = try row.sequenceID(0)
    }
}

/// A one-column rowid row.
struct RowIDValue: SQLRowDecodable, Sendable {
    /// The rowid.
    let value: Int64

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        value = try row.int64(0)
    }
}
