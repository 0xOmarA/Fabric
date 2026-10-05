internal import FabricCore
internal import FabricStore

// The reads of the summary formula over primary tables (DC 3.2, 3.4). Every hot statement reaches its rows
// through a primary key or an index prefix of one room; the member-list reads that sort by user ID run only
// for rooms without a name or alias and are ordinary.

/// The stripped state of a room's invite or knock (hot).
enum InviteRowQuery: StoreQuery {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = InviteRecord

    /// The SQL.
    var sql: StaticString { "SELECT kind, stripped, inviter_nid, received_commit FROM room_invite WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per summarised room.
    var heat: StatementHeat { .hot }
}

/// The validity of every `m.direct` entry naming a room (the table is small: one row per DM entry).
enum DirectEntryQuery: StoreQuery {
    /// By the room key text.
    case forRoom

    /// The room ID text.
    typealias Bindings = String
    /// One entry's validity.
    typealias Row = DirectEntryValidityRow

    /// The SQL.
    var sql: StaticString { "SELECT validity FROM direct_entry WHERE room_key = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One room account-data document (hot).
enum RoomAccountDataQuery: StoreQuery {
    /// By room and type.
    case content

    /// The room and the type.
    typealias Bindings = Parameters<RoomNid, String>
    /// The exact content bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 2 AND room_nid = ? AND type = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per summarised room.
    var heat: StatementHeat { .hot }
}

/// Whether a room has a health record (hot).
enum RoomHealthQuery: StoreQuery {
    /// By room.
    case state

    /// The room.
    typealias Bindings = RoomNid
    /// The state code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT state FROM room_health WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per summarised room.
    var heat: StatementHeat { .hot }
}

/// The server's room hints (hot).
enum ServerHintQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The hints.
    typealias Row = ServerHintRow

    /// The SQL.
    var sql: StaticString { "SELECT heroes, joined_count, invited_count FROM server_hint WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per summarised room.
    var heat: StatementHeat { .hot }
}

/// Up to five members of a room other than the user, by user ID: joined or invited ones (heroes), or ones who
/// left or were banned (an empty room's former members).
///
/// Each membership is read in user-ID order through `room_member_by_membership` (room, membership, user ID) and
/// stops after five rows, at most six index entries with the user skipped, so the read is bounded by the hero
/// count, never by the room (DC 10.2, Law 11).
enum HeroQuery: StoreQuery {
    /// Joined or invited.
    case present
    /// Left or banned.
    case former

    /// The room and the user's integer, when interned.
    typealias Bindings = Parameters<RoomNid, UserNid?>
    /// One member.
    typealias Row = HeroRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .present:
            """
            SELECT user_nid, user_id FROM (
              SELECT user_nid, user_id FROM room_member WHERE room_nid = ?1 AND membership = 1 AND user_nid IS NOT ?2
              ORDER BY user_id LIMIT 5)
            UNION ALL
            SELECT user_nid, user_id FROM (
              SELECT user_nid, user_id FROM room_member WHERE room_nid = ?1 AND membership = 2 AND user_nid IS NOT ?2
              ORDER BY user_id LIMIT 5)
            ORDER BY user_id LIMIT 5
            """
        case .former:
            """
            SELECT user_nid, user_id FROM (
              SELECT user_nid, user_id FROM room_member WHERE room_nid = ?1 AND membership = 4 AND user_nid IS NOT ?2
              ORDER BY user_id LIMIT 5)
            UNION ALL
            SELECT user_nid, user_id FROM (
              SELECT user_nid, user_id FROM room_member WHERE room_nid = ?1 AND membership = 5 AND user_nid IS NOT ?2
              ORDER BY user_id LIMIT 5)
            ORDER BY user_id LIMIT 5
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per summarised room without a name or alias.
    var heat: StatementHeat { .hot }
}

/// How many members other than the user are joined or invited: the maintained `room_member_count` less the
/// user's own row when it counts (two primary-key reads, never a count over the room; DC 10.2, Law 11).
enum PresentCountQuery: StoreQuery {
    /// By room.
    case others

    /// The room and the user's integer, when interned.
    typealias Bindings = Parameters<RoomNid, UserNid?>
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT c.present - EXISTS (
          SELECT 1 FROM room_member AS m WHERE m.room_nid = ?1 AND m.user_nid = ?2 AND m.membership IN (1, 2))
        FROM room_member_count AS c WHERE c.room_nid = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per summarised room without a name or alias.
    var heat: StatementHeat { .hot }
}

/// One invite or knock row.
struct InviteRecord: Sendable, SQLRowDecodable {
    /// Invite or knock.
    let kind: StrippedKind
    /// The exact stripped-state array.
    let stripped: [UInt8]
    /// The inviter, when the stripped state named one.
    let inviter: UserNid?
    /// The commit that delivered the invite.
    let receivedCommit: Int64

    /// Decodes `kind, stripped, inviter_nid, received_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.code(StrippedKind.self, 0)
        stripped = try row.blob(1)
        inviter = try SummaryColumns.optionalUser(row, 2)
        receivedCommit = try row.int64(3)
    }
}

/// One `direct_entry` validity.
struct DirectEntryValidityRow: Sendable, SQLRowDecodable {
    /// The validity.
    let validity: DirectEntryValidity

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        validity = try row.code(DirectEntryValidity.self, 0)
    }
}

/// The server's room hints (Law 17: hints only).
struct ServerHintRow: Sendable, SQLRowDecodable {
    /// `m.heroes` as sent, when sent.
    let heroes: [UInt8]?
    /// `m.joined_member_count`, when sent.
    let joined: Int64?
    /// `m.invited_member_count`, when sent.
    let invited: Int64?

    /// Decodes `heroes, joined_count, invited_count`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        heroes = try row.optionalBlob(0)
        joined = try row.optionalInt64(1)
        invited = try row.optionalInt64(2)
    }
}

/// One member named by a hero query.
struct HeroRow: Sendable, SQLRowDecodable {
    /// The member's integer.
    let user: UserNid
    /// The member's ID.
    let id: UserId

    /// Decodes `user_nid, user_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try RelationColumns.user(row, 0)
        id = try SummaryColumns.user(row, 1)
    }
}
