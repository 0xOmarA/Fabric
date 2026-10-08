package import FabricCore
package import FabricStore

/// The lookup half of `openDM(user)` (DC 9.5): an existing direct room whose other joined or invited members are
/// exactly `user`, the most recently active first, among the rooms the user's own membership qualifies: joined
/// or invited for opening the chat (an invite opens as its invite), joined only for sending into it, since a send
/// waits for the own join (DC 12.4) and an invite the user never accepts would hold it forever. When none exists
/// the caller creates one through the `sync.openDM` intent (W7.1).
///
/// ```swift
/// switch try DirectRooms.existing(with: bob, account: me, presence: .joinedOrInvited, in: snapshot) {
/// case .existing(let room): open(room)
/// case .none: submit(.openDM(bob))
/// }
/// ```
package enum DirectRooms {
    /// The most recently active direct room shared with `user` alone in which the user's own membership is
    /// `presence`, read from a reader's snapshot or inside the writer's transaction (the in-room verification
    /// transport looks the chat up in EI's transaction, EI 1.24).
    package static func existing<Store: RelationsReading & ~Copyable>(
        with user: UserId, account: UserId, presence: DirectRoomPresence, in snapshot: borrowing Store
    ) throws(StoreFailure) -> DirectRoomLookup {
        guard case .interned(let userNid) = try snapshot.lookup(user) else {
            return .none
        }
        let accountNid: UserNid? =
            switch try snapshot.lookup(account) {
            case .interned(let nid): nid
            case .notInterned: nil
            }
        let candidates =
            switch presence {
            case .joinedOrInvited: try snapshot.query(DirectCandidateQuery.joinedOrInvited, NoBindings())
            case .joined: try snapshot.query(DirectCandidateQuery.joined, NoBindings())
            }
        for candidate in candidates {
            let others = try snapshot.query(PresentMembersQuery.others, Parameters(candidate.room, accountNid))
            if others == [userNid] {
                return .existing(candidate.id)
            }
        }
        return .none
    }
}

/// Whether a direct room with a user exists.
package enum DirectRoomLookup: Sendable, Equatable {
    /// This room.
    case existing(RoomId)
    /// None; a new one must be created.
    case none
}

/// Which own memberships make a direct room a candidate of `DirectRooms.existing`.
package enum DirectRoomPresence: Sendable, Equatable {
    /// Joined or invited: the chat to open (`openDM`'s lookup).
    case joinedOrInvited
    /// Joined only: the chat to send into (EI's in-room verification request, EI 1.24).
    case joined
}

/// Direct rooms by the user's own membership, most recently active first (the summary table holds one row per
/// room).
private enum DirectCandidateQuery: StoreQuery {
    /// Joined or invited.
    case joinedOrInvited
    /// Joined only.
    case joined

    /// No parameters.
    typealias Bindings = NoBindings
    /// One room.
    typealias Row = DirectCandidate

    /// The SQL; `own_membership` 1 is joined, 2 invited.
    var sql: StaticString {
        switch self {
        case .joinedOrInvited:
            """
            SELECT s.room_nid, r.room_id FROM room_summary AS s JOIN room_meta AS m ON m.room_nid = s.room_nid
            JOIN room_ref AS r ON r.room_nid = s.room_nid
            WHERE s.directness = 2 AND m.own_membership IN (1, 2) ORDER BY s.bump_commit DESC, s.bump_ts DESC, s.room_nid
            """
        case .joined:
            """
            SELECT s.room_nid, r.room_id FROM room_summary AS s JOIN room_meta AS m ON m.room_nid = s.room_nid
            JOIN room_ref AS r ON r.room_nid = s.room_nid
            WHERE s.directness = 2 AND m.own_membership = 1 ORDER BY s.bump_commit DESC, s.bump_ts DESC, s.room_nid
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The joined or invited members of a room other than the user.
private enum PresentMembersQuery: StoreQuery {
    /// By room.
    case others

    /// The room and the user's integer, when interned.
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

/// One direct room.
private struct DirectCandidate: Sendable, SQLRowDecodable {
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
