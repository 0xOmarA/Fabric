internal import FabricStore

// The statements of `room_unread` (DC 3.5). Only the `UnreadCounts` projection and its recount job write the
// table (backbone 2.3); every write marks `unreadCounts` at the room.

/// Reads the rows of one room.
/// Once per dirty room.
enum UnreadRowsQuery {
    /// Every row of a room, total first, then main, then threads by root.
    /// Binds the room.
    static let ofRoom: some HotQuery<RoomNid, StoredUnreadRow> = SyncModule.hotQuery(
        """
        SELECT thread, root_nid, unread, notify, highlight, certainty, marked_unread
        FROM room_unread WHERE room_nid = ?1 ORDER BY thread, root_nid
        """
    )
}

/// Writes one row.
/// Per changed scope.
enum UnreadRowUpsert {
    /// Insert or replace by key.
    /// Room, scope code, root placeholder or root, unread, notify, highlight, certainty, marked unread.
    static let row: some HotStatement<
        Parameters<RoomNid, UnreadScopeKind, Int64, Int64, Int64, Int64, Int64, MarkedUnread>
    > = SyncModule.hotStatement(
        """
        INSERT INTO room_unread (room_nid, thread, root_nid, unread, notify, highlight, certainty, marked_unread)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
        ON CONFLICT (room_nid, thread, root_nid) DO UPDATE SET
          unread = excluded.unread, notify = excluded.notify, highlight = excluded.highlight,
          certainty = excluded.certainty, marked_unread = excluded.marked_unread
        """
    )
}

/// Deletes one row.
/// Per changed scope.
enum UnreadRowDelete {
    /// One row by key (a thread whose counts fell to zero).
    /// Room, scope code, root.
    static let scope: some HotStatement<Parameters<RoomNid, UnreadScopeKind, Int64>> = SyncModule.hotStatement(
        "DELETE FROM room_unread WHERE room_nid = ?1 AND thread = ?2 AND root_nid = ?3"
    )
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
enum UnreadActiveRoomsQuery {
    /// Rooms whose total counts something.
    /// `room_unread` holds one total row per joined room, never a large table.
    static let withActivity: some StoreQuery<NoBindings, RoomNid> = SyncModule.query(
        "SELECT room_nid FROM room_unread WHERE thread = 1 AND (unread > 0 OR notify > 0 OR highlight > 0) ORDER BY room_nid"
    )
}

/// Sets the `rulesChanged` flag on a room's rows (DC 4.2 "certainty |= rulesChanged").
enum UnreadRulesChangedUpdate {
    /// Every row of a room.
    /// Binds the room.
    static let room: some StoreStatement<RoomNid> = SyncModule.statement(
        "UPDATE room_unread SET certainty = certainty | 8 WHERE room_nid = ?1"
    )
}
