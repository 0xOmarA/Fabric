internal import FabricCore
internal import FabricStore
internal import FabricSync

/// The sidebar uses `sidebar_order`, independent of the directory’s `sort_key` cursor.
nonisolated enum RoomListPageQuery: StoreQuery, SyncStatement {
    /// Every room, in list order.
    case all
    /// Rooms with unread messages, notifications, highlights or the marked-unread flag.
    case unread
    /// The server notices section, the list's last: a seek on the order index from its first sort key (a sort key
    /// starts with its section's code, `RoomSortKey`), so it costs the same steps however many rooms come before.
    case serverNotices
    /// The Low Priority section: a seek on the order index between its section's first sort key and the next
    /// section's, so it costs the same steps however many rooms come before.
    case lowPriority
    /// Pending invitations across the account, excluding requests to join.
    case invitations

    /// The probe limit.
    typealias Bindings = Int64
    /// One row.
    typealias Row = RoomListRow

    var sql: StaticString {
        switch self {
        case .all:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            ORDER BY e.sidebar_order
            LIMIT ?1
            """
        case .unread:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE u.unread > 0 OR u.notify > 0 OR u.highlight > 0 OR u.marked_unread = 2
            ORDER BY e.sidebar_order
            LIMIT ?1
            """
        case .serverNotices:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE e.sort_key >= X'05' AND h.room_nid IS NULL
              AND (u.unread > 0 OR u.notify > 0 OR u.highlight > 0 OR u.marked_unread = 2)
            ORDER BY e.sort_key
            LIMIT ?1
            """
        case .invitations:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            JOIN room_invite AS i ON i.room_nid = e.room_nid AND i.kind = 1
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE e.sort_key >= X'01' AND e.sort_key < X'02'
            ORDER BY e.sort_key
            LIMIT ?1
            """
        case .lowPriority:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE e.sort_key >= X'04' AND e.sort_key < X'05' AND h.room_nid IS NULL
            ORDER BY e.sort_key
            LIMIT ?1
            """
        }
    }
}

/// The joined rooms and direct conversations shown in the list.
nonisolated enum ConversationsSQL {
    /// Two slots immediately before the preview, newest first, regardless of receipts.
    /// Keep a gap, another speaker or a different thread as a stop, never skip past one.
    static let preceding: some StoreQuery<Parameters<String, Int64>, DirectPredecessor> = SyncModule.query(
        """
        SELECT CASE WHEN p.room_nid = e.room_nid AND p.sender_nid = e.sender_nid
                     AND p.type IN ('m.room.message', 'm.room.encrypted') AND p.redaction = 1
                     AND e.origin_ts - p.origin_ts BETWEEN 0 AND ?2 - 1
                     AND NOT EXISTS (SELECT 1 FROM event_thread WHERE event_nid = p.event_nid AND thread <> 1)
                    THEN r.event_id END
        FROM event_ref AS newest
        JOIN event AS e ON e.event_nid = newest.event_nid
        JOIN timeline_item AS last ON last.event_nid = e.event_nid
        JOIN timeline_item AS prior ON prior.sequence_id = last.sequence_id AND prior.order_key < last.order_key
        LEFT JOIN event AS p ON p.event_nid = prior.event_nid
        LEFT JOIN event_ref AS r ON r.event_nid = p.event_nid
        WHERE newest.event_id = ?1
          AND NOT EXISTS (SELECT 1 FROM event_thread WHERE event_nid = e.event_nid AND thread <> 1)
        ORDER BY prior.order_key DESC LIMIT 2
        """
    )

    /// The newly joined room to keep visible while it is selected, even beyond the current alphabetical page.
    /// The joined room.
    /// Room ID and optional space ID.
    /// A point lookup that also enforces the scope of a space.
    static let joinedRoom: some StoreQuery<Parameters<String, Int64?>, RoomListRow> = SyncModule.query(
        """
        SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
               u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
        FROM room_ref AS r
        JOIN room_list_entry AS e ON e.room_nid = r.room_nid
        JOIN room_summary AS s ON s.room_nid = r.room_nid
        LEFT JOIN room_unread AS u ON u.room_nid = r.room_nid AND u.thread = 1 AND u.root_nid = -1
        LEFT JOIN held_room AS h ON h.room_nid = r.room_nid
        WHERE r.room_id = ?1 AND e.section <> 1 AND h.room_nid IS NULL
          AND (?2 IS NULL OR EXISTS (SELECT 1 FROM space_closure AS c WHERE c.space_nid = ?2 AND c.room_nid = r.room_nid))
        """
    )

    /// The DMs page in preview date order, over all eligible rooms before applying the page limit.
    /// Direct chats and the server notices room, optionally restricted to unread rooms.
    /// Binds the probe limit, the account's user ID, the unread-only flag and the candidate offset.
    /// A local echo temporarily replaces the preview event. Keep the previous activity timestamp
    /// until the server assigns the new one, or the room drops below every dated DM for a frame.
    static let directMessagePage: some StoreQuery<Parameters<Int64, String, Int64, Int64>, DatedDirectMessageRow> = SyncModule.query(
        """
        SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
               u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order,
               coalesce(preview.origin_ts, CASE WHEN s.latest_txn IS NOT NULL THEN nullif(s.bump_ts, 0) END) AS preview_ts,
               coalesce(created.origin_ts, membership.origin_ts) AS room_ts, s.directness
        FROM room_list_entry AS e
        JOIN room_ref AS r ON r.room_nid = e.room_nid
        JOIN room_summary AS s ON s.room_nid = e.room_nid
        LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
        LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
        LEFT JOIN event AS preview ON preview.event_nid = s.latest_event_nid
        LEFT JOIN room_state AS c ON preview.event_nid IS NULL AND c.room_nid = e.room_nid AND c.type = 'm.room.create' AND c.state_key = ''
        LEFT JOIN event AS created ON created.event_nid = c.event_nid
        LEFT JOIN room_state AS m ON preview.event_nid IS NULL AND created.event_nid IS NULL
            AND m.room_nid = e.room_nid AND m.type = 'm.room.member' AND m.state_key = ?2
        LEFT JOIN event AS membership ON membership.event_nid = m.event_nid
        WHERE (s.directness = 2 OR e.section = 5 OR
            (s.kind = 1 AND e.section <> 1 AND h.room_nid IS NULL AND (
                (s.name_source = 3 AND json_array_length(CAST(s.display_name AS TEXT), '$.heroes') = 1
                    AND json_extract(CAST(s.display_name AS TEXT), '$.others') = 0)
                OR (s.name_source = 4 AND json_array_length(CAST(s.display_name AS TEXT), '$.empty') = 1))))
          AND (?3 = 0 OR e.section = 1 OR u.unread > 0 OR u.notify > 0 OR u.highlight > 0 OR u.marked_unread = 2)
        ORDER BY preview_ts DESC, room_ts DESC, r.room_id
        LIMIT ?1 OFFSET ?4
        """
    )
}

nonisolated struct DirectPredecessor: SQLRowDecodable {
    let event: EventId?

    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.optionalText(0).flatMap { try? EventId($0) }
    }
}

/// A DMs page row paired with the timestamps the query ordered it by.
nonisolated struct DatedDirectMessageRow: SQLRowDecodable {
    /// The room's regular list facts.
    let row: RoomListRow
    /// The date of the preview or the fallback from room state.
    let date: DirectMessageDate
    /// Whether account data already marks this conversation as direct.
    let directness: Directness

    /// Decodes the regular room columns followed by the two timestamp columns.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        self.row = try RoomListRow(row: row)
        date = try DirectMessageDate(preview: row.optionalInt64(13), room: row.optionalInt64(14))
        directness = try row.code(Directness.self, 15)
    }
}

/// The room list restricted by a key: one section, or the rooms of a space and its subspaces (`space_closure`).
/// The list waits for it at every frame that applies.
nonisolated enum KeyedRoomListQuery: StoreQuery, SyncStatement {
    /// Rooms of one section (the `ListSection` code).
    case section
    /// Rooms inside a space (the space's room integer).
    case space
    /// The unread rooms inside a space: a collapsed section's unread rows and the Unread filter past the page.
    case spaceUnread

    /// The key, then the probe limit.
    typealias Bindings = Parameters<Int64, Int64>
    /// One row.
    typealias Row = RoomListRow

    var sql: StaticString {
        switch self {
        case .section:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE e.section = ?1
            ORDER BY e.sidebar_order
            LIMIT ?2
            """
        case .space:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE e.room_nid IN (SELECT c.room_nid FROM space_closure AS c WHERE c.space_nid = ?1)
            ORDER BY e.sidebar_order
            LIMIT ?2
            """
        case .spaceUnread:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE e.room_nid IN (SELECT c.room_nid FROM space_closure AS c WHERE c.space_nid = ?1)
              AND (u.unread > 0 OR u.notify > 0 OR u.highlight > 0 OR u.marked_unread = 2)
            ORDER BY e.sidebar_order
            LIMIT ?2
            """
        }
    }
}
