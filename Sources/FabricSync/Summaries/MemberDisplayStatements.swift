internal import FabricCore
internal import FabricJSON
internal import FabricStore

// The statements of `member_display` maintenance (DC 3.5, 9.3, 10.1; Law 11). Incremental reads are set-based
// and reach only the rows of the change: the commit's member keys through `room_state_by_commit`, the members
// sharing an affected name through `room_member_by_name`, each with its stored name joined in. A rebuild walks
// one room's members through the primary key, a batch at a time.

/// The members whose member event the running transaction wrote (`room_state.written_commit`), with their
/// index row (absent once the event reads as absent) and their stored name.
enum ChangedMemberQuery: StoreQuery {
    /// By room and pending commit.
    case inCommit

    /// The room and the pending commit.
    typealias Bindings = Parameters<RoomNid, CommitSeq>
    /// One changed member.
    typealias Row = ChangedMember

    /// The SQL.
    var sql: StaticString {
        """
        SELECT u.user_nid, u.user_id, m.display_name, m.membership, d.name FROM room_state AS s
        JOIN user_ref AS u ON u.user_id = s.state_key
        LEFT JOIN room_member AS m ON m.room_nid = s.room_nid AND m.user_nid = u.user_nid
        LEFT JOIN member_display AS d ON d.room_nid = s.room_nid AND d.user_nid = u.user_nid
        WHERE s.room_nid = ?1 AND s.written_commit = ?2 AND s.type = 'm.room.member'
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per commit that changes a room's state.
    var heat: StatementHeat { .hot }
}

/// Every member of one room as name disambiguation reads it (whole-room rebuild and audit only).
enum RoomMemberNamesQuery: StoreQuery {
    /// Every member of the room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One member.
    typealias Row = MemberNameInput

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.user_nid, u.user_id, m.display_name, m.membership FROM room_member AS m
        JOIN user_ref AS u ON u.user_nid = m.user_nid WHERE m.room_nid = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The members of one room whose look-alike key (`name_fold`) is one of a set of keys, with their stored names:
/// complete for each key, so a key's count is exact. `CROSS JOIN` keeps the keys as the outer loop: without it
/// SQLite walks every member of the room and probes the keys for each.
enum MemberNameInputQuery: StoreQuery {
    /// By room and a JSON array of names.
    case named

    /// The room and the names.
    typealias Bindings = Parameters<RoomNid, DisplayNameSet>
    /// One member with its stored name.
    typealias Row = MemberNameState

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.user_nid, u.user_id, m.display_name, m.membership, d.name FROM json_each(?2) AS n
        CROSS JOIN room_member AS m ON m.room_nid = ?1 AND m.name_fold = n.value
        JOIN user_ref AS u ON u.user_nid = m.user_nid
        LEFT JOIN member_display AS d ON d.room_nid = m.room_nid AND d.user_nid = m.user_nid
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per commit that changes a room's state.
    var heat: StatementHeat { .hot }
}

/// One batch of a room's members in user order for a chunked rebuild, each with its stored name and the number
/// of present (joined or invited) members whose display name has its look-alike key.
enum MemberNameBatchQuery: StoreQuery {
    /// The room's first members.
    case first
    /// The members after a user.
    case after

    /// The room, the user to start after for `after`, and the batch size.
    typealias Bindings = MemberBatchBindings
    /// One member with its stored name and its name's count.
    typealias Row = MemberNameCount

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .first:
            """
            SELECT m.user_nid, u.user_id, m.display_name, m.membership, d.name,
              (SELECT count(*) FROM room_member AS o
               WHERE o.room_nid = m.room_nid AND o.name_fold = m.name_fold AND o.membership IN (1, 2))
            FROM room_member AS m JOIN user_ref AS u ON u.user_nid = m.user_nid
            LEFT JOIN member_display AS d ON d.room_nid = m.room_nid AND d.user_nid = m.user_nid
            WHERE m.room_nid = ?1 ORDER BY m.user_nid LIMIT ?2
            """
        case .after:
            """
            SELECT m.user_nid, u.user_id, m.display_name, m.membership, d.name,
              (SELECT count(*) FROM room_member AS o
               WHERE o.room_nid = m.room_nid AND o.name_fold = m.name_fold AND o.membership IN (1, 2))
            FROM room_member AS m JOIN user_ref AS u ON u.user_nid = m.user_nid
            LEFT JOIN member_display AS d ON d.room_nid = m.room_nid AND d.user_nid = m.user_nid
            WHERE m.room_nid = ?1 AND m.user_nid > ?2 ORDER BY m.user_nid LIMIT ?3
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per rebuild chunk.
    var heat: StatementHeat { .hot }
}

/// The bindings of `MemberNameBatchQuery`: the room, the user to start after (none for `first`), the batch size.
struct MemberBatchBindings: SQLBindable {
    /// The room.
    let room: RoomNid
    /// The last user of the previous batch.
    let after: UserNid?
    /// The most members to return.
    let limit: Int64

    /// The query that takes these bindings.
    var query: MemberNameBatchQuery {
        after == nil ? .first : .after
    }

    /// Binds the room, the start when present, then the limit.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try room.bind(to: &cursor)
        if let after {
            try after.bind(to: &cursor)
        }
        try limit.bind(to: &cursor)
    }
}

/// A set of look-alike keys bound as one JSON array of strings, which `json_each` reads back byte for byte.
struct DisplayNameSet: SQLBindable {
    /// The names.
    private let names: Set<ExactName>

    /// The bindings of `names`.
    init(_ names: Set<ExactName>) {
        self.names = names
    }

    /// Binds the JSON text.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        let array = JSONValue.array(names.map { .string($0.text) })
        try String(decoding: array.encoded(), as: UTF8.self).bind(to: &cursor)
    }
}

/// The stored name of one member (hot: per hero of a room without a name).
enum MemberDisplayQuery: StoreQuery {
    /// By room and user.
    case name

    /// The room and the member.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// The name.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT name FROM member_display WHERE room_nid = ? AND user_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per hero.
    var heat: StatementHeat { .hot }
}

/// Stored names of one room.
enum MemberDisplayRowQuery: StoreQuery {
    /// Every row of the room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One row.
    typealias Row = MemberDisplayRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT d.user_nid, u.user_id, d.name FROM member_display AS d JOIN user_ref AS u ON u.user_nid = d.user_nid
        WHERE d.room_nid = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes the stored names of a span of one room's users whose member row is gone, for a chunked rebuild.
enum MemberDisplayOrphanDelete: StoreStatement {
    /// Every user of the room.
    case all
    /// Users up to and including a bound.
    case through
    /// Users after a bound.
    case after
    /// Users after one bound, up to and including another.
    case between

    /// The room and the span's bounds.
    typealias Bindings = Parameters<RoomNid, UserSpan>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .all:
            """
            DELETE FROM member_display WHERE room_nid = ?1
              AND NOT EXISTS (SELECT 1 FROM room_member AS m WHERE m.room_nid = ?1 AND m.user_nid = member_display.user_nid)
            """
        case .through:
            """
            DELETE FROM member_display WHERE room_nid = ?1 AND user_nid <= ?2
              AND NOT EXISTS (SELECT 1 FROM room_member AS m WHERE m.room_nid = ?1 AND m.user_nid = member_display.user_nid)
            """
        case .after:
            """
            DELETE FROM member_display WHERE room_nid = ?1 AND user_nid > ?2
              AND NOT EXISTS (SELECT 1 FROM room_member AS m WHERE m.room_nid = ?1 AND m.user_nid = member_display.user_nid)
            """
        case .between:
            """
            DELETE FROM member_display WHERE room_nid = ?1 AND user_nid > ?2 AND user_nid <= ?3
              AND NOT EXISTS (SELECT 1 FROM room_member AS m WHERE m.room_nid = ?1 AND m.user_nid = member_display.user_nid)
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The users one chunk of a member-name rebuild covers, by `user_nid`.
enum UserSpan: SQLBindable {
    /// Every user.
    case all
    /// Users up to and including this one.
    case through(UserNid)
    /// Users after this one.
    case after(UserNid)
    /// Users after the first, up to and including the second.
    case between(after: UserNid, through: UserNid)

    /// The span from the user after `start` (every user when `nil`) up to `end` (no end when `nil`).
    init(after start: UserNid?, through end: UserNid?) {
        self =
            switch (start, end) {
            case (.none, .none): .all
            case (.none, .some(let end)): .through(end)
            case (.some(let start), .none): .after(start)
            case (.some(let start), .some(let end)): .between(after: start, through: end)
            }
    }

    /// The delete for this span.
    var orphanDelete: MemberDisplayOrphanDelete {
        switch self {
        case .all: .all
        case .through: .through
        case .after: .after
        case .between: .between
        }
    }

    /// Binds the span's bounds in order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .all:
            break
        case .through(let user), .after(let user):
            try user.bind(to: &cursor)
        case .between(let start, let end):
            try start.bind(to: &cursor)
            try end.bind(to: &cursor)
        }
    }
}

/// Writes or replaces one name (hot).
enum MemberDisplayWrite: StoreStatement {
    /// The upsert.
    case upsert

    /// Room, member, name.
    typealias Bindings = Parameters<RoomNid, UserNid, String>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO member_display (room_nid, user_nid, name) VALUES (?, ?, ?)
        ON CONFLICT (room_nid, user_nid) DO UPDATE SET name = excluded.name
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per changed name.
    var heat: StatementHeat { .hot }
}

/// Deletes one name (hot).
enum MemberDisplayDelete: StoreStatement {
    /// The delete.
    case one

    /// Room and member.
    typealias Bindings = Parameters<RoomNid, UserNid>

    /// The SQL.
    var sql: StaticString { "DELETE FROM member_display WHERE room_nid = ? AND user_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per removed member.
    var heat: StatementHeat { .hot }
}

/// Deletes every name of a room before a rebuild writes them again.
enum MemberDisplayClear: StoreStatement {
    /// The delete.
    case room

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM member_display WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

extension MemberNameInput: SQLRowDecodable {
    /// Decodes `user_nid, user_id, display_name, membership`; the display name as drawn, a blank one read as absent;
    /// a stored ID that no longer validates is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try RelationColumns.user(row, 0)
        id = try SummaryColumns.user(row, 1)
        displayName = Self.usable(try row.optionalText(2))
        membership = try row.code(Membership.self, 3)
    }

    /// A display name as drawn (`DisplayNames.visible`), when present and not blank once nothing invisible is left.
    static func usable(_ text: String?) -> String? {
        text.map(DisplayNames.visible).flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    }
}

extension MemberNameState: SQLRowDecodable {
    /// Decodes `user_nid, user_id, display_name, membership, name`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        input = try MemberNameInput(row: row)
        stored = try row.optionalText(4)
    }
}

extension MemberNameCount: SQLRowDecodable {
    /// Decodes `user_nid, user_id, display_name, membership, name, count`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try MemberNameState(row: row)
        sharing = Int(try row.int64(5))
    }
}

extension ChangedMember: SQLRowDecodable {
    /// Decodes `user_nid, user_id, display_name, membership, name`, where `membership` is `NULL` once the
    /// member's row is gone.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try RelationColumns.user(row, 0)
        id = try SummaryColumns.user(row, 1)
        switch try row.optionalInt64(3) {
        case .none:
            current = nil
        case .some(let raw):
            guard let membership = Membership(rawValue: raw) else {
                throw row.failure(3, .unknownCode(raw))
            }
            current = MemberNameInput(
                user: user, id: id, displayName: MemberNameInput.usable(try row.optionalText(2)), membership: membership)
        }
        stored = try row.optionalText(4)
    }
}

extension MemberDisplayRow: SQLRowDecodable {
    /// Decodes `user_nid, user_id, name`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try RelationColumns.user(row, 0)
        id = try SummaryColumns.user(row, 1)
        name = try row.text(2)
    }
}
