internal import FabricCore
internal import FabricStore

/// The people directory in the order of its display names, for an empty From popover.
enum PeopleAlphabeticalQuery: StoreQuery {
    /// The first rows.
    case first

    /// The most rows.
    typealias Bindings = Int64
    /// The rows.
    typealias Row = PeopleRow

    /// The SQL: a scan of the directory's content with a sort, run once per popover opening.
    var sql: StaticString { "SELECT user_id, display_name FROM people_word ORDER BY display_name, user_id LIMIT ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Every room directory row, for an empty In popover.
enum RoomDirectoryAllQuery: StoreQuery {
    /// The first rows.
    case first

    /// The most rows.
    typealias Bindings = Int64
    /// The rows.
    typealias Row = RoomDirectoryRowRead

    /// The SQL: a scan of the directory's content, run once per popover opening.
    var sql: StaticString { "SELECT rowid, name, alias, members FROM room_directory_word LIMIT ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// One room's directory row.
enum RoomDirectoryRowQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = RoomDirectoryRowRead

    /// The SQL.
    var sql: StaticString { "SELECT rowid, name, alias, members FROM room_directory_word WHERE rowid = ?" }
    /// `search`.
    var module: SchemaModuleID { .search }
    /// Once per resolved conversation.
    var heat: StatementHeat { .hot }
}

/// The display name a user has in any room this store holds, named ones first; a row exists when the store knows the
/// user from any room, left ones included.
enum KnownMemberNameQuery: StoreQuery {
    /// By user.
    case ofUser

    /// The user.
    typealias Bindings = UserNid
    /// The name, empty when the user has none.
    typealias Row = String

    /// The SQL, over `room_member_by_user`.
    var sql: StaticString {
        "SELECT coalesce(display_name, '') FROM room_member WHERE user_nid = ? ORDER BY display_name IS NULL LIMIT 1"
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
    /// Once per resolved user ID.
    var heat: StatementHeat { .hot }
}

/// The direct conversations the account is joined to or invited to in which a user is joined or invited.
enum DirectRoomsOfUserQuery: StoreQuery {
    /// By user.
    case ofUser

    /// The user.
    typealias Bindings = UserNid
    /// The rooms.
    typealias Row = RoomNid

    /// The SQL, over `room_member_by_user`.
    var sql: StaticString {
        """
        SELECT m.room_nid FROM room_member AS m
        JOIN room_summary AS s ON s.room_nid = m.room_nid
        JOIN room_meta AS r ON r.room_nid = m.room_nid
        WHERE m.user_nid = ? AND m.membership IN (1, 2) AND s.directness = 2 AND r.own_membership IN (1, 2)
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
    /// Once per resolved `in:@person`.
    var heat: StatementHeat { .hot }
}

/// Whether a room is a space (`RoomKind.space`).
enum RoomKindQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The `RoomKind` code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT kind FROM room_summary WHERE room_nid = ?" }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
    /// Once per resolved conversation name.
    var heat: StatementHeat { .hot }
}

/// The joined conversations of a space and its subspaces (`space_closure`), the subspaces themselves left out.
enum SpaceConversationsQuery: StoreQuery {
    /// By space.
    case ofSpace

    /// The space.
    typealias Bindings = RoomNid
    /// The conversations.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString {
        """
        SELECT c.room_nid FROM space_closure AS c
        JOIN room_meta AS r ON r.room_nid = c.room_nid
        LEFT JOIN room_summary AS s ON s.room_nid = c.room_nid
        WHERE c.space_nid = ? AND c.room_nid <> c.space_nid AND r.own_membership = 1 AND coalesce(s.kind, 1) <> 2
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

/// The rooms a user is joined or invited in.
enum MemberRoomsOfUserQuery: StoreQuery {
    /// By user.
    case ofUser

    /// The user.
    typealias Bindings = UserNid
    /// The rooms.
    typealias Row = RoomNid

    /// The SQL, over `room_member_by_user`.
    var sql: StaticString { "SELECT room_nid FROM room_member WHERE user_nid = ? AND membership IN (1, 2)" }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
    /// Once per person a limited caller is offered.
    var heat: StatementHeat { .hot }
}
