package import FabricCore
package import FabricStore
internal import FabricJSON

/// The lookup half of `openDM(user)` (DC 9.5): an existing direct room whose other joined or invited members are
/// exactly `user`, the most recently active first, among the rooms the user's own membership qualifies: joined
/// or invited for opening the chat (an invite opens as its invite), joined only for sending into it, since a send
/// waits for the own join (DC 12.4) and an invite the user never accepts would hold it forever. When none exists
/// the caller creates one through the `sync.openDM` intent (W7.1).
///
/// A room is a direct room with `user` by the account's `m.direct` (spec "Direct Messaging": the map from a user ID
/// to the rooms that are direct chats with that user): the map lists it under `user`, or the map lists it under no one
/// and the account's own invite carried `is_direct` (or a guest holds its accepted direct invite). A room the map lists
/// only under someone else is never `user`'s chat, whoever its members are now. The members then decide among those: a
/// room `user` left, or one a third person joined or was invited to, is not reused.
///
/// A lazy-loading server sends only the member events of a batch's senders (spec "Lazy-loading room members"), so a
/// room whose member list is partial may hold no row for `user` at all. Such a room still qualifies when the server's
/// summary names `user` as its one hero and counts exactly two joined or invited members, and no stored row names a
/// third: otherwise every lazily loaded direct chat looked like no chat with `user`, and opening one created a second
/// room (W13.1's `lazy-everywhere` sweep, BB CR-W13-3).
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
        let userNid: UserNid? =
            switch try snapshot.lookup(user) {
            case .interned(let nid): nid
            case .notInterned: nil
            }
        let accountNid: UserNid? =
            switch try snapshot.lookup(account) {
            case .interned(let nid): nid
            case .notInterned: nil
            }
        let candidates =
            switch presence {
            case .joinedOrInvited: try snapshot.query(DirectCandidateQuery.joinedOrInvited, user.rawValue)
            case .joined: try snapshot.query(DirectCandidateQuery.joined, user.rawValue)
            }
        for candidate in candidates {
            let others = try snapshot.query(PresentMembersQuery.others, Parameters(candidate.room, accountNid))
            if let userNid, others == [userNid] {
                return .existing(candidate.id)
            }
            if others.allSatisfy({ $0 == userNid }),
                let hint = try snapshot.query(PartialMemberHintQuery.ofRoom, candidate.room).first,
                hint.namesOnly(user, besides: account)
            {
                return .existing(candidate.id)
            }
        }
        return .none
    }
}

/// The server's summary of a room whose member list is partial, read when the stored members cannot say who shares
/// the room (`DirectRooms`).
private enum PartialMemberHintQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The summary.
    typealias Row = PartialMemberHint

    /// The SQL; `member_coverage` 1 is partial.
    var sql: StaticString {
        """
        SELECT h.heroes, h.joined_count, h.invited_count FROM room_meta AS m JOIN server_hint AS h ON h.room_nid = m.room_nid
        WHERE m.room_nid = ?1 AND m.member_coverage = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// `m.heroes` and the member counts of a room whose member list is partial.
private struct PartialMemberHint: Sendable, SQLRowDecodable {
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

    /// Whether the summary says the room holds `account` and `user` alone: `user` is its one hero besides `account`, and
    /// the joined and invited members are two (a server sends a count when it changes, so an invited count never sent
    /// is none).
    func namesOnly(_ user: UserId, besides account: UserId) -> Bool {
        guard let heroes, let joined else {
            return false
        }
        let present = joined.addingReportingOverflow(invited ?? 0)
        guard !present.overflow, present.partialValue == 2 else {
            return false
        }
        let elements = (try? JSONDocument.parse(heroes).root.elements()) ?? []
        let named = elements.compactMap { try? UserId(json: $0) }.filter { $0 != account }
        return named == [user]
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

/// The direct rooms of one person by the user's own membership, most recently active first (the summary table holds
/// one row per room): direct rooms `m.direct` lists under the person, or under no one at all (a direct invite before
/// the map names it, a guest's held chat).
private enum DirectCandidateQuery: StoreQuery {
    /// Joined or invited.
    case joinedOrInvited
    /// Joined only.
    case joined

    /// The person's user ID, the key of their `m.direct` entries.
    typealias Bindings = String
    /// One room.
    typealias Row = DirectCandidate

    /// The SQL; `own_membership` 1 is joined, 2 invited; `directness` 2 is direct; `validity` 1 is a valid entry.
    var sql: StaticString {
        switch self {
        case .joinedOrInvited:
            """
            SELECT s.room_nid, r.room_id FROM room_summary AS s JOIN room_meta AS m ON m.room_nid = s.room_nid
            JOIN room_ref AS r ON r.room_nid = s.room_nid
            WHERE s.directness = 2 AND m.own_membership IN (1, 2)
            AND (EXISTS (SELECT 1 FROM direct_entry AS d WHERE d.room_key = r.room_id AND d.validity = 1 AND d.user_key = ?1)
              OR NOT EXISTS (SELECT 1 FROM direct_entry AS d WHERE d.room_key = r.room_id AND d.validity = 1))
            ORDER BY s.bump_commit DESC, s.bump_ts DESC, s.room_nid
            """
        case .joined:
            """
            SELECT s.room_nid, r.room_id FROM room_summary AS s JOIN room_meta AS m ON m.room_nid = s.room_nid
            JOIN room_ref AS r ON r.room_nid = s.room_nid
            WHERE s.directness = 2 AND m.own_membership = 1
            AND (EXISTS (SELECT 1 FROM direct_entry AS d WHERE d.room_key = r.room_id AND d.validity = 1 AND d.user_key = ?1)
              OR NOT EXISTS (SELECT 1 FROM direct_entry AS d WHERE d.room_key = r.room_id AND d.validity = 1))
            ORDER BY s.bump_commit DESC, s.bump_ts DESC, s.room_nid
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
