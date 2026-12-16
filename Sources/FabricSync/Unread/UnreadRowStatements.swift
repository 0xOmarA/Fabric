internal import FabricStore

// The statements of `room_unread` (DC 3.5). Only the `UnreadCounts` projection and its recount job write the
// table (backbone 2.3); every write marks `unreadCounts` at the room.

/// Reads the rows of one room.
/// Once per dirty room.
enum UnreadRowsQuery: StoreQuery, SyncStatement, HotStatement {
    /// Every row of a room, total first, then main, then threads by root.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One row.
    typealias Row = StoredUnreadRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT thread, root_nid, unread, notify, highlight, certainty, marked_unread
        FROM room_unread WHERE room_nid = ?1 ORDER BY thread, root_nid
        """
    }
}

/// Writes one row.
/// Per changed scope.
enum UnreadRowUpsert: SyncStatement, HotStatement {
    /// Insert or replace by key.
    case row

    /// Room, scope code, root placeholder or root, unread, notify, highlight, certainty, marked unread.
    typealias Bindings = Parameters<RoomNid, UnreadScopeKind, Int64, Int64, Int64, Int64, Int64, MarkedUnread>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_unread (room_nid, thread, root_nid, unread, notify, highlight, certainty, marked_unread)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
        ON CONFLICT (room_nid, thread, root_nid) DO UPDATE SET
          unread = excluded.unread, notify = excluded.notify, highlight = excluded.highlight,
          certainty = excluded.certainty, marked_unread = excluded.marked_unread
        """
    }
}

/// Deletes one row.
/// Per changed scope.
enum UnreadRowDelete: SyncStatement, HotStatement {
    /// One row by key (a thread whose counts fell to zero).
    case scope

    /// Room, scope code, root.
    typealias Bindings = Parameters<RoomNid, UnreadScopeKind, Int64>

    /// The SQL.
    var sql: StaticString { "DELETE FROM room_unread WHERE room_nid = ?1 AND thread = ?2 AND root_nid = ?3" }
}

/// Deletes the rows of a room.
/// Per rebuilt room.
enum UnreadRoomRowsDelete: SyncStatement, HotStatement {
    /// The thread rows, before a rebuild writes the threads that still count.
    case threads
    /// Every row: a room the user is not joined to has no counts (PN 1.11.1 "Excluded").
    case all

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .threads: "DELETE FROM room_unread WHERE room_nid = ?1 AND thread = 3"
        case .all: "DELETE FROM room_unread WHERE room_nid = ?1"
        }
    }
}

/// Finds rooms with unread activity, for the push-rule change of DC 4.2.
enum UnreadActiveRoomsQuery: StoreQuery, SyncStatement {
    /// Rooms whose total counts something.
    case withActivity

    /// No parameters.
    typealias Bindings = NoBindings
    /// The room.
    typealias Row = RoomNid

    /// The SQL; `room_unread` holds one total row per joined room, never a large table.
    var sql: StaticString {
        "SELECT room_nid FROM room_unread WHERE thread = 1 AND (unread > 0 OR notify > 0 OR highlight > 0) ORDER BY room_nid"
    }
}

/// Sets the `rulesChanged` flag on a room's rows (DC 4.2 "certainty |= rulesChanged").
enum UnreadRulesChangedUpdate: SyncStatement {
    /// Every row of a room.
    case room

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "UPDATE room_unread SET certainty = certainty | 8 WHERE room_nid = ?1" }
}
