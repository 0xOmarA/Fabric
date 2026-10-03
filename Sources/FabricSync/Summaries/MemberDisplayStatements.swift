internal import FabricCore
internal import FabricStore

// The statements of `member_display` maintenance (DC 3.5, 9.3). The per-name and per-commit reads walk one
// room's rows of `room_member` or `room_state` through their primary keys inside SQLite and return only the
// matching rows; point reads and writes go through `member_display`'s primary key.

/// The members whose member event the running transaction wrote (`room_state.written_commit`).
enum ChangedMemberQuery: StoreQuery {
    /// By room and pending commit.
    case inCommit

    /// The room and the pending commit.
    typealias Bindings = Parameters<RoomNid, CommitSeq>
    /// One changed member.
    typealias Row = MemberNameInput

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.user_nid, u.user_id, m.display_name, m.membership FROM room_state AS s
        JOIN user_ref AS u ON u.user_id = s.state_key
        JOIN room_member AS m ON m.room_nid = s.room_nid AND m.user_nid = u.user_nid
        WHERE s.room_nid = ?1 AND s.type = 'm.room.member' AND s.written_commit = ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Members of one room as name disambiguation reads them.
enum MemberNameInputQuery: StoreQuery {
    /// Every member of the room.
    case ofRoom
    /// The members whose display name is exactly the bound one.
    case named

    /// The room, plus the display name for `named`.
    typealias Bindings = MemberNameBindings
    /// One member.
    typealias Row = MemberNameInput

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .ofRoom:
            """
            SELECT m.user_nid, u.user_id, m.display_name, m.membership FROM room_member AS m
            JOIN user_ref AS u ON u.user_nid = m.user_nid WHERE m.room_nid = ?1
            """
        case .named:
            """
            SELECT m.user_nid, u.user_id, m.display_name, m.membership FROM room_member AS m
            JOIN user_ref AS u ON u.user_nid = m.user_nid WHERE m.room_nid = ?1 AND m.display_name = ?2
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The bindings of `MemberNameInputQuery`: the room alone, or the room and a display name.
struct MemberNameBindings: SQLBindable {
    /// The room.
    private let room: RoomNid
    /// The display name, for `named`.
    private let name: String?

    /// The room alone.
    init(_ room: RoomNid) {
        self.room = room
        name = nil
    }

    /// The room and a display name.
    init(_ room: RoomNid, _ name: String) {
        self.room = room
        self.name = name
    }

    /// Binds the room, then the name when present.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try room.bind(to: &cursor)
        if let name {
            try name.bind(to: &cursor)
        }
    }
}

/// The stored name of one member (hot: per changed member and per hero).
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
    /// Per changed member and per hero.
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

/// Stored names whose member row is gone (a complete snapshot removed the member).
enum MemberDisplayOrphanQuery: StoreQuery {
    /// The orphans of one room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One orphan.
    typealias Row = MemberDisplayRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT d.user_nid, u.user_id, d.name FROM member_display AS d JOIN user_ref AS u ON u.user_nid = d.user_nid
        WHERE d.room_nid = ?1
          AND NOT EXISTS (SELECT 1 FROM room_member AS m WHERE m.room_nid = d.room_nid AND m.user_nid = d.user_nid)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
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
    /// Decodes `user_nid, user_id, display_name, membership`; a blank display name reads as absent, and a stored
    /// ID that no longer validates is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try RelationColumns.user(row, 0)
        id = try SummaryColumns.user(row, 1)
        displayName = try row.optionalText(2).flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
        membership = try row.code(Membership.self, 3)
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
