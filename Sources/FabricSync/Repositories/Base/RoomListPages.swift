package import FabricCore
package import FabricStore

extension ReadTransaction {
    /// A page and its continuation use the same ordering. Read visibility and trust in this snapshot too.
    package func roomListPage(after cursor: [UInt8]? = nil, limit: PageLimit) throws(StoreFailure)
        -> RoomListSlice
    {
        let rows: [RoomListRow]
        if let cursor {
            rows = try query(roomListPageAfterQuery, Parameters(cursor, limit.probe))
        } else {
            rows = try query(roomListFirstPageQuery, limit.probe)
        }
        return RoomListSlice(rows, limit: limit)
    }
}

/// One row of the room list.
package struct RoomListRow: Sendable, Hashable {
    /// The room.
    package let room: RoomId
    /// Its section.
    package let section: ListSection
    /// Its position: the next page starts after it.
    package let sortKey: [UInt8]
    /// The independently indexed order used by the sidebar.
    package let sidebarOrder: [UInt8]
    /// The encoded `RoomDisplayName` the summary projection wrote (DC 10.2); presentation formats it.
    package let displayName: EncodedRoomDisplayName
    /// Failed or pending sends, shown in every filter (R12).
    package let sendQueue: SendQueueState
    /// Whether the room is degraded (R12).
    package let health: SummaryHealth
    /// The room-total counts.
    package let unread: RoomListUnread
    /// Whether the row is a member's or a room held after a removal or a ban (DC 10.5).
    package let standing: RoomListStanding
}

/// Why a room is in the list (DC 10.5): the user belongs to it, asked to join it, or the list holds it after a removal
/// or a ban until it is forgotten or removed from the list (`HeldRooms`; the kind, sender and reason are
/// `RoomFacts.hold`'s).
package enum RoomListStanding: Sendable, Hashable {
    /// Joined or invited. A page row reads it for a knocked room too; the room list's read, which looks up the own
    /// membership of each Invitations row, gives a knocked room `knocked`.
    case member
    /// Asked to join: own membership `knock` (DESIGN.md 3.4.3, `knocking.yaml`).
    case knocked
    /// Held after a removal or a ban.
    case held(HeldKind)
}

/// Fetch one extra row to tell whether more follow, but resume after the last row actually shown.
package struct RoomListSlice: Sendable {
    package let items: [RoomListRow]
    package let next: [UInt8]?

    package init(_ rows: [RoomListRow], limit: PageLimit) {
        if rows.count > limit.value {
            items = Array(rows.prefix(limit.value))
            next = items.last?.sortKey
        } else {
            items = rows
            next = nil
        }
    }
}

/// The bytes of an encoded `RoomDisplayName` (`room_summary.display_name`, never empty, DC 10.2).
package struct EncodedRoomDisplayName: Sendable, Hashable {
    /// The encoding the summary projection defines.
    package let bytes: [UInt8]

    /// The projected name read from room_summary.display_name.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// A room's room-total unread row as the list shows it.
package enum RoomListUnread: Sendable, Hashable {
    /// The counts projection has written the row.
    case counted(UnreadTotals)
    /// The counts projection has not written the row yet.
    case notCounted
}

/// The room-total counts of `room_unread` (DC 11.3).
package struct UnreadTotals: Sendable, Hashable {
    /// Unread messages.
    package let unread: Int64
    /// Messages that notify.
    package let notify: Int64
    /// Highlights.
    package let highlight: Int64
    /// The `UnreadUncertaintyCause` bits; no bit set means the counts are exact (DC 22, row 22.1).
    package let uncertainty: UnreadUncertaintyBits
    /// The `m.marked_unread` flag.
    package let marked: MarkedUnread
}

/// The `room_unread.certainty` bitset, interpreted by the counts projection (W3.3).
package struct UnreadUncertaintyBits: Sendable, Hashable {
    /// The stored bits.
    package let rawValue: Int64
}

/// The first page of the list.
/// The first frame waits for it.
/// Rows in `sort_key` order.
/// Binds the page's probe limit.
private let roomListFirstPageQuery: some HotQuery<Int64, RoomListRow> = SyncModule.hotQuery(
    """
    SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
           u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
    FROM room_list_entry AS e
    JOIN room_ref AS r ON r.room_nid = e.room_nid
    JOIN room_summary AS s ON s.room_nid = e.room_nid
    LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
    LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
    ORDER BY e.sort_key
    LIMIT ?
    """
)

/// The page after a cursor.
/// Scrolling waits for it.
/// Rows after a sort key, in order.
/// Binds the cursor's sort key and the probe limit.
private let roomListPageAfterQuery: some HotQuery<Parameters<[UInt8], Int64>, RoomListRow> = SyncModule.hotQuery(
    """
    SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
           u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind, e.sidebar_order
    FROM room_list_entry AS e
    JOIN room_ref AS r ON r.room_nid = e.room_nid
    JOIN room_summary AS s ON s.room_nid = e.room_nid
    LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
    LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
    WHERE e.sort_key > ?
    ORDER BY e.sort_key
    LIMIT ?
    """
)

extension RoomListRow: SQLRowDecodable {
    /// Decodes one row; a room ID that no longer validates is `corruptRow(.outOfRange)`, and a half-present
    /// unread row is `corruptRow(.missingColumn)`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let roomText = try row.text(0)
        do {
            room = try RoomId(roomText)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        section = try row.code(ListSection.self, 1)
        sortKey = try row.blob(2)
        sidebarOrder = try row.blob(12)
        displayName = EncodedRoomDisplayName(bytes: try row.blob(3))
        sendQueue = try row.code(SendQueueState.self, 4)
        health = try row.code(SummaryHealth.self, 5)
        unread = try RoomListUnread(row: row)
        switch try row.optionalInt64(11) {
        case .none:
            standing = .member
        case .some(let code):
            guard let kind = HeldKind(rawValue: code) else {
                throw row.failure(11, .unknownCode(code))
            }
            standing = .held(kind)
        }
    }
}

extension RoomListUnread {
    /// Decodes columns 6 to 10, which the `LEFT JOIN` leaves all `NULL` when the counts row is missing.
    fileprivate init(row: borrowing RowCursor) throws(StoreFailure) {
        switch try row.optionalInt64(6) {
        case .none:
            self = .notCounted
        case .some(let unread):
            self = .counted(
                UnreadTotals(
                    unread: unread, notify: try row.int64(7), highlight: try row.int64(8),
                    uncertainty: UnreadUncertaintyBits(rawValue: try row.int64(9)),
                    marked: try row.code(MarkedUnread.self, 10)))
        }
    }
}
