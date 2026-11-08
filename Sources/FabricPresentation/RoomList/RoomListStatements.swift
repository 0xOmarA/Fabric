internal import FabricStore
internal import FabricSync

/// The room list's page reads with their filters (DC 10.6 "Filtered list": the first-page query with predicates).
///
/// DC's `RoomListPages` reads each page in a reader hop of its own; a view-model update must read its rows and the
/// summaries beside them in one hop (PERF-07), so presentation runs the same statement shape inside its own
/// snapshot. Rows decode through DC's `RoomListRow`, so the columns, codes and corruption rules are DC's. Every
/// statement is prepared against a migrated store and plan-checked by `StatementPlanTests` (lint L11).
nonisolated enum RoomListPageQuery: StoreQuery {
    /// Every room, in list order.
    case all
    /// Rooms with unread messages, notifications, highlights or the marked-unread flag.
    case unread
    /// Direct chats and the server notices room (section 5), which the DMs view lists though `m.direct` seldom names
    /// it (DESIGN.md 3.5.5).
    case direct
    /// The server notices section, the list's last: a seek on the order index from its first sort key (a sort key
    /// starts with its section's code, `RoomSortKey`), so it costs the same steps however many rooms come before.
    case serverNotices
    /// The Low Priority section: a seek on the order index between its section's first sort key and the next
    /// section's, so it costs the same steps however many rooms come before.
    case lowPriority
    /// The unread rooms of `direct`: the DMs view's Unread filter past its page (DESIGN.md 3.5.5).
    case directUnread

    /// The probe limit.
    typealias Bindings = Int64
    /// One row.
    typealias Row = RoomListRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .all:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            ORDER BY e.sort_key
            LIMIT ?1
            """
        case .unread:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE u.unread > 0 OR u.notify > 0 OR u.highlight > 0 OR u.marked_unread = 2
            ORDER BY e.sort_key
            LIMIT ?1
            """
        case .direct:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE s.directness = 2 OR e.section = 5
            ORDER BY e.sort_key
            LIMIT ?1
            """
        case .serverNotices:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE e.sort_key >= X'05'
            ORDER BY e.sort_key
            LIMIT ?1
            """
        case .lowPriority:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE e.sort_key >= X'04' AND e.sort_key < X'05'
            ORDER BY e.sort_key
            LIMIT ?1
            """
        case .directUnread:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE (s.directness = 2 OR e.section = 5) AND (u.unread > 0 OR u.notify > 0 OR u.highlight > 0 OR u.marked_unread = 2)
            ORDER BY e.sort_key
            LIMIT ?1
            """
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// The list waits for it at every frame that applies.
    var heat: StatementHeat { .hot }
}

/// The room list restricted by a key: one section, or the rooms of a space and its subspaces (`space_closure`).
nonisolated enum KeyedRoomListQuery: StoreQuery {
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

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .section:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE e.section = ?1
            ORDER BY e.sort_key
            LIMIT ?2
            """
        case .space:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE e.room_nid IN (SELECT c.room_nid FROM space_closure AS c WHERE c.space_nid = ?1)
            ORDER BY e.sort_key
            LIMIT ?2
            """
        case .spaceUnread:
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE e.room_nid IN (SELECT c.room_nid FROM space_closure AS c WHERE c.space_nid = ?1)
              AND (u.unread > 0 OR u.notify > 0 OR u.highlight > 0 OR u.marked_unread = 2)
            ORDER BY e.sort_key
            LIMIT ?2
            """
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// The list waits for it at every frame that applies.
    var heat: StatementHeat { .hot }
}
