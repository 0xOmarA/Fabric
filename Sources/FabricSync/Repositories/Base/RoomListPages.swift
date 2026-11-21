package import FabricCore
package import FabricProtocol
package import FabricStore

/// The room list's page queries (DC 2.7 step 2, 10.6): one indexed read of `room_list_entry` in `sort_key`
/// order joined with `room_summary`, the room-total `room_unread` row and the room's hold (`held_room`).
///
/// This is the query the first frame waits for (5 ms for 2,000 rooms, 350 ms to the first frame, backbone
/// 9.1), so it reads exactly the rows it shows and never scans a large table (`hotStatementsNeverScanLargeTables`).
/// `RoomListRepository` (W3.4) builds filters, badges and freshness on top of these pages.
///
/// ```swift
/// let pages = RoomListPages(reader: RepositoryReader(readers: pool, area: .roomList, migrations: catalog))
/// let first = try await pages.firstPage(limit: try PageLimit(60))
/// ```
package struct RoomListPages: Sendable {
    /// The repository base, for the `roomList` area.
    private let reader: RepositoryReader

    /// Pages read through `reader`.
    package init(reader: RepositoryReader) {
        self.reader = reader
    }

    /// The first `limit` rows of the list.
    package func firstPage(limit: PageLimit) async throws(StoreFailure)
        -> RepositoryRead<ValuePage<RoomListRow, RoomListCursor>>
    {
        try await reader.read { snapshot throws(StoreFailure) in
            ValuePage(fetched: try snapshot.query(RoomListFirstPageQuery.page, limit.probe), limit: limit, cursor: \.cursor)
        }
    }

    /// The result of looking for a default Home conversation.
    package enum FirstHomeRoom: Sendable {
        /// The most recently active joined conversation.
        case room(RoomId)
        /// No eligible conversation is available.
        case empty
    }

    /// Finds the most recently active joined conversation across the Home sections in one local snapshot.
    package static func mostRecentJoined(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FirstHomeRoom {
        guard let raw = try snapshot.query(FirstHomeRoomQuery.recent, NoBindings()).first,
            let room = try? RoomId(raw)
        else { return .empty }
        return .room(room)
    }

    /// The `limit` rows that follow `cursor`.
    package func page(after cursor: RoomListCursor, limit: PageLimit) async throws(StoreFailure)
        -> RepositoryRead<ValuePage<RoomListRow, RoomListCursor>>
    {
        try await reader.read { snapshot throws(StoreFailure) in
            ValuePage(
                fetched: try snapshot.query(RoomListPageAfterQuery.page, Parameters(cursor.sortKey, limit.probe)),
                limit: limit, cursor: \.cursor)
        }
    }

    /// The account's user tags, by display name (`UserTagReads.tags(in:)`).
    package func userTags() async throws(StoreFailure) -> RepositoryRead<[UserTag]> {
        try await reader.read { snapshot throws(StoreFailure) in try UserTagReads.tags(in: snapshot) }
    }

    /// The first `limit` rows under the user tag `tag`, in that tag's `order`.
    package func firstPage(tagged tag: TagName, limit: PageLimit) async throws(StoreFailure)
        -> RepositoryRead<ValuePage<RoomListRow, RoomListCursor>>
    {
        try await reader.read { snapshot throws(StoreFailure) in
            ValuePage(fetched: try UserTagReads.rooms(tagged: tag, probe: limit.probe, in: snapshot), limit: limit, cursor: \.cursor)
        }
    }

    /// The `limit` rows under the user tag `tag` that follow `cursor`.
    package func page(tagged tag: TagName, after cursor: RoomListCursor, limit: PageLimit) async throws(StoreFailure)
        -> RepositoryRead<ValuePage<RoomListRow, RoomListCursor>>
    {
        try await reader.read { snapshot throws(StoreFailure) in
            ValuePage(
                fetched: try UserTagReads.rooms(tagged: tag, after: cursor, probe: limit.probe, in: snapshot), limit: limit, cursor: \.cursor)
        }
    }
}

/// The default conversation when there is no saved selection. The visible list's section order cannot choose it.
private enum FirstHomeRoomQuery: StoreQuery {
    /// The room with the newest activity, breaking ties in the same order as the room list.
    case recent

    /// The query takes no parameters.
    typealias Bindings = NoBindings
    /// The validated room ID as stored.
    typealias Row = String

    /// Only joined conversations that the Home list can show are eligible.
    var sql: StaticString {
        """
        SELECT r.room_id FROM room_list_entry AS e
        JOIN room_ref AS r ON r.room_nid = e.room_nid
        JOIN room_summary AS s ON s.room_nid = e.room_nid
        JOIN room_meta AS m ON m.room_nid = e.room_nid
        WHERE m.own_membership = 1 AND s.kind = 1
        ORDER BY s.bump_commit DESC, s.bump_ts DESC, s.room_nid
        LIMIT 1
        """
    }

    /// The query uses the existing sync projections.
    var module: SchemaModuleID { .sync }
}

/// One row of the room list.
package struct RoomListRow: Sendable, Hashable {
    /// The room.
    package let room: RoomId
    /// Its section.
    package let section: ListSection
    /// Its position: the next page starts after it.
    package let cursor: RoomListCursor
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

/// A room-list position: the row's `sort_key` (memcmp order of section, activity and room, DC 10.5).
package struct RoomListCursor: Sendable, Hashable {
    /// The sort key bytes.
    package let sortKey: [UInt8]

    /// The position of the row whose sort key is `sortKey` (a cursor a caller kept, such as agent access's sealed page
    /// cursor, 7.1).
    package init(sortKey: [UInt8]) {
        self.sortKey = sortKey
    }
}

/// The bytes of an encoded `RoomDisplayName` (`room_summary.display_name`, never empty, DC 10.2).
package struct EncodedRoomDisplayName: Sendable, Hashable {
    /// The encoding the summary projection defines.
    package let bytes: [UInt8]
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
private enum RoomListFirstPageQuery: StoreQuery {
    /// Rows in `sort_key` order.
    case page

    /// The page's probe limit.
    typealias Bindings = Int64
    /// One row.
    typealias Row = RoomListRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
               u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
        FROM room_list_entry AS e
        JOIN room_ref AS r ON r.room_nid = e.room_nid
        JOIN room_summary AS s ON s.room_nid = e.room_nid
        LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
        LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
        ORDER BY e.sort_key
        LIMIT ?
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// The first frame waits for it.
    var heat: StatementHeat { .hot }
}

/// The page after a cursor.
private enum RoomListPageAfterQuery: StoreQuery {
    /// Rows after a sort key, in order.
    case page

    /// The cursor's sort key and the probe limit.
    typealias Bindings = Parameters<[UInt8], Int64>
    /// One row.
    typealias Row = RoomListRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
               u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
        FROM room_list_entry AS e
        JOIN room_ref AS r ON r.room_nid = e.room_nid
        JOIN room_summary AS s ON s.room_nid = e.room_nid
        LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
        LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
        WHERE e.sort_key > ?
        ORDER BY e.sort_key
        LIMIT ?
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Scrolling waits for it.
    var heat: StatementHeat { .hot }
}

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
        cursor = RoomListCursor(sortKey: try row.blob(2))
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
