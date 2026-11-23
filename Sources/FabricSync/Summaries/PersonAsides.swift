package import FabricCore
package import FabricStore

/// What is shown dimmed beside a person's name (`PersonAside`, lead 2026-11-23), read from what this Mac holds: the
/// one place that decides it, for a conversation's sender lines and member list (`inConversation`) and for the rows,
/// cards and profile that name a person outside one conversation (`lookAlike`).
///
/// A person's name itself is always their display name alone (`PersonName`).
///
/// ```swift
/// let aside = try PersonAsides.inConversation(of: sender, in: room, own: account, snapshot: snapshot)
/// ```
package enum PersonAsides {
    /// Beside `user`'s name in `room`'s transcript and member list: their user ID while they are joined or invited and
    /// another member joined or invited now shows exactly their name; else their server, when it is not the account's
    /// and their name looks like that of someone else in the room or of someone the account shares another conversation
    /// with (`lookAlike`), who is not on their server; else nothing. Without `own` (the member list, which names no
    /// account) only the user ID is given.
    package static func inConversation(of user: UserId, in room: RoomId, own: UserId?, store: borrowing ReadTransaction)
        throws(StoreFailure) -> PersonAside?
    {
        guard case .interned(let roomNid) = try store.lookup(room), case .interned(let userNid) = try store.lookup(user),
            let name = try RoomSummaryRead.shownName(of: user, nid: userNid, in: roomNid, store: store)
        else {
            return nil
        }
        guard name != user.rawValue, let key = MemberNameKey.of(name) else {
            return nil
        }
        let alike = try store.query(PresentAlikeNamesQuery.sharing, Parameters(roomNid, key.text, userNid))
        let present = try store.query(MemberStandingQuery.membership, Parameters(roomNid, userNid)).first.flatMap(Membership.init(rawValue:))
        if present == .join || present == .invite, alike.contains(where: { DisplayNames.visible($0) == name }) {
            return .userId(user)
        }
        guard let own, user.server != own.server else {
            return nil
        }
        if !alike.isEmpty {
            return .server(user.server)
        }
        return try lookAlike(of: user, named: name, own: own, store: store).map { .server($0.server) }
    }

    /// The person `user` (named `name`) looks like, when `user` is on another server than the account's and someone
    /// joined to a room the account has joined, who is neither `user` nor on `user`'s server, has a display name that
    /// looks like `name`: the dimmed server of a row, card or notification and the profile's sentence. Nil otherwise:
    /// two people of the account's own server with alike names are not told apart.
    package static func lookAlike<T: RoomStateQuerying & ~Copyable>(of user: UserId, named name: String, own: UserId, store: borrowing T)
        throws(StoreFailure) -> LookAlike?
    {
        guard user.server != own.server, let key = MemberNameKey.of(name) else {
            return nil
        }
        guard let other = try store.query(LookAlikeElsewhereQuery.of, Parameters(key.text, user.rawValue, user.server.rawValue)).first else {
            return nil
        }
        return LookAlike(server: user.server, name: UserText(DisplayNames.visible(other)))
    }

    /// `lookAlike(of:named:own:store:)` for `user` named as `room` names them.
    package static func lookAlike(of user: UserId, in room: RoomId, own: UserId, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> LookAlike?
    {
        guard user.server != own.server, case .interned(let roomNid) = try snapshot.lookup(room), case .interned(let userNid) = try snapshot.lookup(user),
            let name = try RoomSummaryRead.shownName(of: user, nid: userNid, in: roomNid, store: snapshot)
        else {
            return nil
        }
        return try lookAlike(of: user, named: name, own: own, store: snapshot)
    }
}

/// A person from another server whose name looks like the name of someone the account shares a conversation with.
package struct LookAlike: Sendable, Equatable {
    /// The person's server, shown dimmed beside their name.
    package let server: ServerName
    /// The display name of the person they look like, as drawn.
    package let name: UserText
}

/// The display names of the joined or invited members of one room, other than one user, whose look-alike key is a given
/// one, through `room_member_by_fold`.
private enum PresentAlikeNamesQuery: StoreQuery {
    /// Up to eight of them.
    case sharing

    /// The room, the key (`name_fold`) and the user left out.
    typealias Bindings = Parameters<RoomNid, String, UserNid>
    /// Each one's `displayname` as their member event carries it.
    typealias Row = String

    /// The SQL; `membership` codes 1 and 2 are `join` and `invite`.
    var sql: StaticString {
        """
        SELECT coalesce(display_name, '') FROM room_member WHERE room_nid = ?1 AND name_fold = ?2 AND membership IN (1, 2) AND user_nid <> ?3
        LIMIT 8
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per sender of a page.
    var heat: StatementHeat { .hot }
}

/// The display name of one member joined to a room the account has joined (`room_meta`'s own membership) whose
/// look-alike key is a given one, who is neither a given user nor on a given server: each joined room is sought through
/// `room_member_by_fold`.
private enum LookAlikeElsewhereQuery: StoreQuery {
    /// By key, user and server.
    case of

    /// The key, the user's ID and the user's server.
    typealias Bindings = Parameters<String, String, String>
    /// That member's display name.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT other.display_name FROM room_meta AS joined
        JOIN room_member AS other ON other.room_nid = joined.room_nid AND other.name_fold = ?1 AND other.membership = 1
        WHERE joined.own_membership = 1 AND other.user_id <> ?2 AND other.display_name IS NOT NULL
          AND substr(other.user_id, instr(other.user_id, ':') + 1) <> ?3
        LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
