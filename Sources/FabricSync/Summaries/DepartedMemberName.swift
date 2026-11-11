package import FabricCore
internal import FabricJSON
package import FabricStore

/// The name a person who is no longer in a room went by there (Slack names a person the same way on every row,
/// `messages/034`). Their member event now (a leave, a removal or a ban) usually carries no `displayname`, so the room's
/// disambiguated name for them is their bare user ID (`MemberDisplay`), while their join, leave and removal lines read
/// the name those events carry. Their message rows take the same name: the newest of their member events in the room
/// that names one, in its content or its `unsigned.prev_content` (a leave's previous content is the member's last
/// state), disambiguated as `name (user id)` when a member who is joined or invited now uses it.
///
/// ```swift
/// if let name = try DepartedMemberName.read(of: sender, in: room, snapshot: snapshot) { label = .named(name) }
/// ```
package enum DepartedMemberName {
    /// The member events read, newest first, before giving up on finding a name.
    static let searched: Int64 = 8

    /// The last name of `user` in `room` while their membership there is a leave or a ban; nil for a present member,
    /// for one the store holds no member row of, and when none of their member events names them.
    package static func read(of user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UserText? {
        guard case .interned(let roomNid) = try snapshot.lookup(room), case .interned(let userNid) = try snapshot.lookup(user),
            let code = try snapshot.query(MemberStandingQuery.membership, Parameters(roomNid, userNid)).first,
            let membership = Membership(rawValue: code), membership == .leave || membership == .ban
        else {
            return nil
        }
        for raw in try snapshot.query(MemberEventsQuery.newestFirst, Parameters(roomNid, user.rawValue, searched)) {
            guard let name = lastName(in: raw) else {
                continue
            }
            let shared = try snapshot.query(PresentNameQuery.sharing, Parameters(roomNid, name, userNid)).first != nil
            return UserText(shared ? "\(name) (\(user.rawValue))" : name)
        }
        return nil
    }

    /// The display name a stored member event names: its content's, else its previous content's; nil when neither has a
    /// string that is not blank.
    static func lastName(in raw: [UInt8]) -> String? {
        guard let root = (try? JSONDocument.parse(raw))?.root else {
            return nil
        }
        for content in [root["content"], root["unsigned"]?["prev_content"]] {
            if let name = try? content?["displayname"]?.string(), name.contains(where: { !$0.isWhitespace }) {
                return name
            }
        }
        return nil
    }
}

/// A member's membership in a room now (hot: per departed sender of a timeline page), seeking `room_member`'s key.
enum MemberStandingQuery: StoreQuery {
    /// By room and user.
    case membership

    /// The room and the member.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// The `Membership` code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT membership FROM room_member WHERE room_nid = ?1 AND user_nid = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per sender of a page.
    var heat: StatementHeat { .hot }
}

/// A member's stored member events in a room, newest first (hot: per departed sender of a page), through the partial
/// index on member events by state key.
enum MemberEventsQuery: StoreQuery {
    /// Newest first, up to a limit.
    case newestFirst

    /// The room, the member's user ID and the limit.
    typealias Bindings = Parameters<RoomNid, String, Int64>
    /// The stored envelope.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString {
        """
        SELECT raw FROM event WHERE room_nid = ?1 AND type = 'm.room.member' AND state_key = ?2
        ORDER BY origin_ts DESC LIMIT ?3
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per departed sender of a page.
    var heat: StatementHeat { .hot }
}

/// Whether a member other than one user, joined or invited now, uses a display name (hot: per departed sender of a
/// page), through `room_member_by_name`.
enum PresentNameQuery: StoreQuery {
    /// Any one such member.
    case sharing

    /// The room, the name and the user left out.
    typealias Bindings = Parameters<RoomNid, String, UserNid>
    /// The member.
    typealias Row = Int64

    /// The SQL; `membership` codes 1 and 2 are `join` and `invite`.
    var sql: StaticString {
        """
        SELECT user_nid FROM room_member WHERE room_nid = ?1 AND display_name = ?2 AND membership IN (1, 2) AND user_nid <> ?3
        LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per departed sender of a page.
    var heat: StatementHeat { .hot }
}
