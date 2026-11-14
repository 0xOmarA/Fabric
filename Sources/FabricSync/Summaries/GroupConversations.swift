package import FabricCore
package import FabricStore

/// The group conversation New Message to several people reuses (DESIGN.md 3.17.1, Slack's multi-person message): a
/// room the account has joined that is no direct chat, no space, and has neither a name nor an address (it is named
/// from its members, as a group New Message makes is), whose other joined or invited members are exactly `people`;
/// the most recently active first. A room whose member list the server sent only partly cannot show who shares it,
/// so it is never reused; a room someone left or joined since no longer matches. When none exists the caller creates
/// the group when the first message is sent.
///
/// ```swift
/// switch try GroupConversations.existing(with: [ava, ben], account: me, in: snapshot) {
/// case .existing(let room): show(room)
/// case .none: offerNewGroup()
/// }
/// ```
package enum GroupConversations {
    /// The most recently active unnamed group of `account` with exactly `people` besides itself.
    package static func existing<Store: RelationsReading & ~Copyable>(
        with people: Set<UserId>, account: UserId, in snapshot: borrowing Store
    ) throws(StoreFailure) -> DirectRoomLookup {
        var wanted: Set<UserNid> = []
        for person in people {
            guard case .interned(let nid) = try snapshot.lookup(person) else {
                return .none
            }
            wanted.insert(nid)
        }
        let accountNid: UserNid? =
            switch try snapshot.lookup(account) {
            case .interned(let nid): nid
            case .notInterned: nil
            }
        guard wanted.count >= 2 else {
            return .none
        }
        for candidate in try snapshot.query(GroupCandidateQuery.joined, NoBindings()) {
            let others = try snapshot.query(GroupMembersQuery.others, Parameters(candidate.room, accountNid))
            if Set(others) == wanted, others.count == wanted.count {
                return .existing(candidate.id)
            }
        }
        return .none
    }
}

/// Joined, unnamed, non-direct rooms whose member list is complete, most recently active first.
private enum GroupCandidateQuery: StoreQuery {
    /// Joined ones.
    case joined

    /// No parameters.
    typealias Bindings = NoBindings
    /// One room.
    typealias Row = GroupCandidate

    /// The SQL; `own_membership` 1 is joined, `directness` 1 not direct, `kind` 1 a room, `name_source` 3 named from its
    /// members, `member_coverage` 1 partial.
    var sql: StaticString {
        """
        SELECT s.room_nid, r.room_id FROM room_summary AS s JOIN room_meta AS m ON m.room_nid = s.room_nid
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        WHERE m.own_membership = 1 AND s.directness = 1 AND s.kind = 1 AND s.name_source = 3 AND m.member_coverage IS NOT 1
        ORDER BY s.bump_commit DESC, s.bump_ts DESC, s.room_nid
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The joined or invited members of a room other than the account.
private enum GroupMembersQuery: StoreQuery {
    /// By room.
    case others

    /// The room and the account's integer, when interned.
    typealias Bindings = Parameters<RoomNid, UserNid?>
    /// One member.
    typealias Row = UserNid

    /// The SQL.
    var sql: StaticString {
        "SELECT user_nid FROM room_member WHERE room_nid = ?1 AND membership IN (1, 2) AND user_nid IS NOT ?2 ORDER BY user_nid"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One candidate room.
private struct GroupCandidate: Sendable, SQLRowDecodable {
    /// The room's integer.
    let room: RoomNid
    /// The room's ID.
    let id: RoomId

    /// Decodes `room_nid, room_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try RelationColumns.room(row, 0)
        id = try SummaryColumns.roomID(row, 1)
    }
}
