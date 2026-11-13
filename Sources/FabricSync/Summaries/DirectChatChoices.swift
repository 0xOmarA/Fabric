package import FabricCore
package import FabricStore
internal import FabricE2EE

/// Which direct chat with a person a message goes to (DC 9.5's reuse order; agent access 6.5, 15.8): a joined direct
/// chat whose other joined or invited members are exactly that person, the most recently active first; else a pending
/// direct invitation from that person (they invited the user, `is_direct`), whose stripped state seldom lists them as
/// a member, or one shared with that person alone, which messaging them accepts; else none, and the caller creates one
/// (`OpenDMCommand`). A chat the person left has them as no present member, so it is never reused. The grant's room
/// filter applies inside the read: a chat it hides is `hidden`, never named, so the caller refuses instead of creating
/// a second chat beside it (agent access 4.10).
///
/// ```swift
/// switch try await account.read(DirectChatChoices.self).choice(with: bob) {
/// case .joined(let room): send(into: room)
/// case .invited(let room): accept(room)
/// case .hidden: throw .encryptedConversationsExcluded
/// case .none: create()
/// }
/// ```
package struct DirectChatChoices: AgentReadable {
    /// The account's readers.
    private let readers: ReaderPool
    /// The grant's room filter.
    private let rooms: GrantRoomFilter

    /// The choices over `scope`'s readers and room filter.
    package init(scope: AccountReadScope) {
        readers = scope.readers
        rooms = scope.rooms
    }

    /// The chat with `person`, in DC 9.5's order.
    package func choice(with person: UserId) async throws(StoreFailure) -> DirectChatChoice {
        try await readers.read { [rooms] snapshot throws(StoreFailure) -> DirectChatChoice in
            guard case .bound(let own) = try IdentityBindingStore.user(in: snapshot) else {
                return .none
            }
            return try Self.choice(with: person, account: own, rooms: rooms, in: snapshot)
        }.value
    }

    /// The chat of `account` with `person` in DC 9.5's order, read in `snapshot`, with `rooms` hiding what the grant
    /// leaves out: the one lookup behind every place that starts a direct chat (File › New Message, a profile's
    /// Message, a search result's person, a `chat` link, the agent's message tool), so each reuses the same room.
    package static func choice(
        with person: UserId, account: UserId, rooms: GrantRoomFilter, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> DirectChatChoice {
        let facts = RoomFacts(account: account)
        if case .existing(let room) = try DirectRooms.existing(with: person, account: account, presence: .joined, in: snapshot) {
            return try shown(room, facts: facts, rooms: rooms, in: snapshot) ? .joined(room) : .hidden
        }
        if case .interned(let inviter) = try snapshot.lookup(person), let room = try snapshot.query(DirectInvitationQuery.from, inviter).first?.room {
            return try shown(room, facts: facts, rooms: rooms, in: snapshot) ? .invited(room) : .hidden
        }
        if case .existing(let room) = try DirectRooms.existing(with: person, account: account, presence: .joinedOrInvited, in: snapshot) {
            return try shown(room, facts: facts, rooms: rooms, in: snapshot) ? .invited(room) : .hidden
        }
        return .none
    }

    /// Whether `rooms` shows `room`: always, unless it leaves encrypted conversations out and the room's state, or an
    /// invitation's stripped state, has `m.room.encryption`.
    private static func shown(_ room: RoomId, facts: RoomFacts, rooms: GrantRoomFilter, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> Bool
    {
        guard case .unencryptedOnly = rooms else {
            return true
        }
        switch try facts.encryption(of: room, in: snapshot) {
        case .encrypted: return false
        case .unencrypted, .unknown: return try !facts.strippedStateShowsEncryption(of: room, in: snapshot)
        }
    }
}

/// The direct chat a message to a person goes to (`DirectChatChoices.choice(with:)`).
package enum DirectChatChoice: Sendable, Hashable {
    /// A joined chat shared with the person alone.
    case joined(RoomId)
    /// A pending direct invitation shared with the person alone.
    case invited(RoomId)
    /// A chat exists and the grant hides it.
    case hidden
    /// None: create one.
    case none
}

/// The pending direct invitations a person sent the user, the most recently active first: the user is invited, the
/// person is the invitation's inviter, and the room counts as direct (its own invite carried `is_direct`, or `m.direct`
/// lists it).
private enum DirectInvitationQuery: StoreQuery {
    /// By inviter.
    case from

    /// The inviter.
    typealias Bindings = UserNid
    /// The room.
    typealias Row = InvitedRoom

    /// The SQL; `own_membership` 2 is invited, `directness` 2 direct.
    var sql: StaticString {
        """
        SELECT r.room_id FROM room_invite AS i JOIN room_meta AS m ON m.room_nid = i.room_nid
        JOIN room_summary AS s ON s.room_nid = i.room_nid JOIN room_ref AS r ON r.room_nid = i.room_nid
        WHERE i.inviter_nid = ?1 AND m.own_membership = 2 AND s.directness = 2 ORDER BY s.bump_commit DESC, s.bump_ts DESC, i.room_nid
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One invited room's ID.
private struct InvitedRoom: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomId

    /// Decodes `room_id`; stored text that is no longer a room ID is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let text = try row.text(0)
        do {
            room = try RoomId(text)
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}
