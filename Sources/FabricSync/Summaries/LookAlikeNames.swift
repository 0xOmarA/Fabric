package import FabricCore
package import FabricStore

/// Whether a person's name in one room looks like the name of someone else the account knows in another (hostile-input
/// A8): in a direct chat nobody else stands beside the other person, so the room alone never tells a look-alike of a
/// colleague apart. Their name is then shown with their user ID, as the room's own disambiguation would show it.
///
/// ```swift
/// if let shown = try LookAlikeNames.shownElsewhere(user: peer, in: dm, in: snapshot) { title = shown }
/// ```
package enum LookAlikeNames {
    /// `user`'s name in `room` with their user ID after it ("Alice (@mallory:evil.org)"), when someone other than them
    /// joined to another room the account has joined (the account itself among them) has a display name with the same
    /// look-alike key; nil when nobody does, when the store names them in `room` already with their ID, or holds no name
    /// for them.
    package static func shownElsewhere<T: RoomStateQuerying & ~Copyable>(user: UserId, in room: RoomId, in txn: borrowing T) throws(StoreFailure)
        -> UserText?
    {
        guard case .interned(let roomNid) = try txn.lookup(room) else {
            return nil
        }
        let rows = try txn.query(LookAlikeElsewhereQuery.ofMember, Parameters(roomNid.value, user.rawValue))
        guard let name = rows.first, !name.hasSuffix(" (\(user.rawValue))") else {
            return nil
        }
        return UserText("\(name) (\(user.rawValue))")
    }
}

/// The stored name of one member of a room when a joined member of another room the account joined (`room_meta`'s own
/// membership), other than that member, has the same look-alike key (`name_fold`): the member's row in the room, the
/// account's joined rooms, and the key in each through `room_member_by_fold`.
private enum LookAlikeElsewhereQuery: StoreQuery {
    /// By room and member.
    case ofMember

    /// The room's integer and the member's user ID.
    typealias Bindings = Parameters<Int64, String>
    /// The member's stored name.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT d.name FROM room_member AS them
        JOIN member_display AS d ON d.room_nid = them.room_nid AND d.user_nid = them.user_nid
        WHERE them.room_nid = ?1 AND them.user_id = ?2 AND them.name_fold IS NOT NULL
          AND EXISTS (
            SELECT 1 FROM room_meta AS joined
            JOIN room_member AS other ON other.room_nid = joined.room_nid AND other.name_fold = them.name_fold AND other.membership = 1
            WHERE joined.own_membership = 1 AND joined.room_nid <> ?1 AND other.user_nid <> them.user_nid)
        LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
