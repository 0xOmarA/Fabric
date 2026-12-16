internal import FabricCore
internal import FabricStore

/// The statements of the room and people directories (DC 3.6, 14.6): FabricSearch's reads of `sync` tables and
/// the writes of its four FTS5 tables, whose rowids are `room_nid` and `user_nid`.

/// Reads a room's own membership.
/// Once per room whose directory row is refreshed.
enum OwnMembershipQuery: StoreQuery, SyncStatement, HotStatement {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The membership code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT own_membership FROM room_meta WHERE room_nid = ?" }
}

/// Reads the stored bytes of a valid state event with an empty state key.
/// Three per refreshed room.
enum RoomStateRawQuery: StoreQuery, SyncStatement, HotStatement {
    /// By room and type.
    case byType

    /// The room and the type.
    typealias Bindings = Parameters<RoomNid, String>
    /// The event bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.raw FROM room_state AS s JOIN event AS e ON e.event_nid = s.event_nid
        WHERE s.room_nid = ? AND s.type = ? AND s.state_key = '' AND s.validity = 1
        """
    }
}

/// Reads an invite's or knock's stripped state.
enum InviteStrippedQuery: StoreQuery, SyncStatement {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The exact JSON array.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT stripped FROM room_invite WHERE room_nid = ?" }
}

/// Reads the number of joined and invited members of a room.
/// Once per refreshed room.
enum PresentMembersQuery: StoreQuery, SyncStatement, HotStatement {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT present FROM room_member_count WHERE room_nid = ?" }
}

/// Reads whether a room is a DM.
/// Once per refreshed room.
enum DirectnessQuery: StoreQuery, SyncStatement, HotStatement {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The `Directness` code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT directness FROM room_summary WHERE room_nid = ?" }
}

/// One joined or invited member of a small room.
struct DirectoryMember: SQLRowDecodable, Sendable {
    /// The user ID.
    let userId: String
    /// The display name, when the member event has one.
    let displayName: String?

    /// Decodes `user_id, display_name`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        userId = try row.text(0)
        displayName = try row.optionalText(1)
    }
}

/// Reads up to `?` joined or invited members of a room in user-ID order.
/// Once per refreshed small room.
enum SmallRoomMembersQuery: StoreQuery, SyncStatement, HotStatement {
    /// By room.
    case ofRoom

    /// The room and the limit.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// The members.
    typealias Row = DirectoryMember

    /// The SQL; `room_member_by_membership` holds `(room_nid, membership, user_id)`.
    var sql: StaticString {
        "SELECT user_id, display_name FROM room_member WHERE room_nid = ? AND membership IN (1, 2) ORDER BY user_id LIMIT ?"
    }
}

/// Reads the member keys a commit wrote in a room (`room_state_by_commit`), so a member change refreshes only
/// the changed members' people rows (Law 11).
/// Once per room with a membership mark.
enum ChangedMembersQuery: StoreQuery, SyncStatement, HotStatement {
    /// By room and commit.
    case inCommit

    /// The room and the commit.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// The member user IDs (state keys).
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT state_key FROM room_state WHERE room_nid = ? AND written_commit = ? AND type = 'm.room.member'"
    }
}

/// Reads a user's display names in the rooms the account has joined, where the user is joined too.
/// Once per changed member.
enum JoinedNamesQuery: StoreQuery, SyncStatement, HotStatement {
    /// By user.
    case ofUser

    /// The user.
    typealias Bindings = UserNid
    /// One row per shared joined room: the display name there, if any.
    typealias Row = OptionalName

    /// The SQL; `room_member_by_user` holds `(user_nid, membership)`.
    var sql: StaticString {
        """
        SELECT m.display_name FROM room_member AS m JOIN room_meta AS r ON r.room_nid = m.room_nid
        WHERE m.user_nid = ? AND m.membership = 1 AND r.own_membership = 1
        """
    }
}

/// A nullable text column.
struct OptionalName: SQLRowDecodable, Sendable {
    /// The text, when present.
    let name: String?

    /// Decodes one nullable column.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        name = try row.optionalText(0)
    }
}

/// Reads the next members of a room by user integer.
enum RoomMemberPageQuery: StoreQuery, SyncStatement {
    /// One page.
    case page

    /// The room, the integer to continue after, the page size.
    typealias Bindings = Parameters<RoomNid, Int64, Int64>
    /// The users.
    typealias Row = UserNid

    /// The SQL; the primary key is `(room_nid, user_nid)`.
    var sql: StaticString { "SELECT user_nid FROM room_member WHERE room_nid = ? AND user_nid > ? ORDER BY user_nid LIMIT ?" }
}

/// Writes of the room directory (both tokenizations).
enum RoomDirectoryWrite: SearchStatement {
    /// The trigram table row.
    case insertTrigram
    /// The word table row.
    case insertWord

    /// room, name, aliases, topic, members.
    typealias Bindings = Parameters<RoomNid, String, String, String, String>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insertTrigram: "INSERT INTO room_directory_tri (rowid, name, alias, topic, members) VALUES (?, ?, ?, ?, ?)"
        case .insertWord: "INSERT INTO room_directory_word (rowid, name, alias, topic, members) VALUES (?, ?, ?, ?, ?)"
        }
    }
}

/// Deletes of the room directory.
enum RoomDirectoryDelete: SearchStatement {
    /// The trigram table row.
    case trigram
    /// The word table row.
    case word

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .trigram: "DELETE FROM room_directory_tri WHERE rowid = ?"
        case .word: "DELETE FROM room_directory_word WHERE rowid = ?"
        }
    }
}

/// Writes of the people directory (both tokenizations).
enum PeopleWrite: SearchStatement {
    /// The trigram table row.
    case insertTrigram
    /// The word table row.
    case insertWord

    /// user, display names, user ID.
    typealias Bindings = Parameters<UserNid, String, String>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insertTrigram: "INSERT INTO people_tri (rowid, display_name, user_id) VALUES (?, ?, ?)"
        case .insertWord: "INSERT INTO people_word (rowid, display_name, user_id) VALUES (?, ?, ?)"
        }
    }
}

/// Deletes of the people directory.
enum PeopleDelete: SearchStatement {
    /// The trigram table row.
    case trigram
    /// The word table row.
    case word

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .trigram: "DELETE FROM people_tri WHERE rowid = ?"
        case .word: "DELETE FROM people_word WHERE rowid = ?"
        }
    }
}
