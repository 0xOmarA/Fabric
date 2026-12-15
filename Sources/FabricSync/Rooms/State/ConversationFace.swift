package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// Who a conversation is drawn as wherever it is drawn as a picture: the sidebar's rows, the conversation header, the
/// room intro (DESIGN.md C28 "Which avatar a conversation shows"). One rule for all of them, so a person is the same
/// figure in the same colour everywhere (the owner's report of 2026-11-17: a conversation with someone who left was the
/// room's letter in the sidebar and the person in the conversation).
///
/// - A person's conversation is one the account's data marks direct (`m.direct`), or one with no name, no address and
///   no picture of its own whose members other than the account are exactly one person, joined, invited or left. It is
///   drawn as that person, by their user ID, also after they left.
/// - A conversation marked direct with two or more other current members is a group: its first member by user ID leads.
/// - A conversation marked direct that only ever held the account is the account's own, drawn as the account.
/// - A conversation marked direct whose other person is not known yet (no member read, no server summary naming one)
///   is drawn as a person not known yet, never as a colour from the room's ID that changes a moment later.
/// - Anything else is drawn as a room.
///
/// While the member list is lazily loaded, the server's summary (`m.joined_member_count`, `m.invited_member_count`,
/// `m.heroes`) decides how many other people there are, so a large room whose index holds one sender is never taken
/// for a person's conversation.
///
/// ```swift
/// switch try ConversationFaces.face(of: room, own: me, summary: summary, in: snapshot) {
/// case .person(let user): showPerson(user)
/// case .group(let lead, let others): showGroup(lead, others)
/// case .personNotKnown: showPlaceholder()
/// case .room: showMonogram()
/// }
/// ```
package enum ConversationFace: Sendable, Hashable {
    /// The conversation is this person's.
    case person(UserId)
    /// A direct conversation with `others` other current members, led by `lead`.
    case group(lead: UserId, others: Int)
    /// A direct conversation whose person is not known yet.
    case personNotKnown
    /// A room.
    case room

    /// The person the conversation is drawn as, if it is one person's.
    package var person: UserId? {
        if case .person(let user) = self { user } else { nil }
    }
}

/// Reads `ConversationFace`.
package enum ConversationFaces {
    /// An unnamed, invite-only room with one known peer can be listed as a DM even when account data omits it.
    /// Once the peer leaves, the empty title and member state must both point to a one-to-one conversation.
    package static func unmarkedDirectPeer<Store: UnreadReading & ~Copyable>(
        of room: RoomId, own: UserId, summary: RoomSummaryRecord, joinRule: JoinRuleReading, in store: borrowing Store
    ) throws(StoreFailure) -> UserId? {
        guard summary.kind == .room, joinRule == .rule("invite") else { return nil }
        let departed: Bool
        switch summary.displayName {
        case .heroes(let heroes, others: 0) where heroes.count == 1: departed = false
        case .empty(let former) where former.count == 1: departed = true
        default: return nil
        }
        let facts = RoomFacts(account: own)
        // The summary can carry the peer's picture. Only a photo set on the room establishes its own identity.
        if summary.avatar != nil, case .content(let content) = try facts.state("m.room.avatar", of: room, in: store),
            (try? RoomAvatarContent(json: content))?.url != nil
        {
            return nil
        }
        switch (departed, try otherPeople(of: room, own: own, facts: facts, requiringKnownCount: true, in: store)) {
        case (false, .one(let peer)), (true, .former(let peer)): return peer
        default: return nil
        }
    }

    /// Who `room` is drawn as for the account `own`, read with its `summary`: whether the account's data marks it direct,
    /// and whether it has a name, an address or a picture of its own (the summary's name source and avatar, so a room
    /// with its own identity costs no read at all: the sidebar's first frame runs no statement more for it).
    package static func face<Store: UnreadReading & ~Copyable>(of room: RoomId, own: UserId, summary: RoomSummaryRecord, in store: borrowing Store)
        throws(StoreFailure) -> ConversationFace
    {
        let direct = summary.directness == .direct
        if !direct, summary.displayName.source == .name || summary.displayName.source == .canonicalAlias {
            return .room
        }
        let facts = RoomFacts(account: own)
        if !direct, summary.avatar != nil {
            // A newly invited peer can supply the summary photo before m.direct arrives. Use the sidebar's
            // same test for a private pair so the header and intro don't briefly present a channel.
            let rule = try facts.joinRule(of: room, in: store)
            let peer = try unmarkedDirectPeer(of: room, own: own, summary: summary, joinRule: rule, in: store)
            return peer.map(ConversationFace.person) ?? .room
        }
        let people = try otherPeople(of: room, own: own, facts: facts, in: store)
        switch (direct, people) {
        case (_, .one(let user)), (_, .former(let user)): return .person(user)
        case (true, .several(let lead, let count)): return .group(lead: lead, others: count)
        case (true, .alone): return .person(own)
        case (true, .none): return .personNotKnown
        case (false, .several), (false, .none), (false, .alone): return .room
        }
    }

    /// The people of a room besides the account.
    private enum OtherPeople: Equatable {
        /// Nobody known.
        case none
        /// Nobody besides the account, ever: the account's own conversation.
        case alone
        /// Exactly one current peer.
        case one(UserId)
        /// Nobody else remains, and exactly one former peer is known.
        case former(UserId)
        /// Two or more current members, the first by user ID leading.
        case several(lead: UserId, count: Int)
    }

    /// The room's people besides `own`: its current members (joined or invited); with none, the one who left (a person
    /// who left a one-to-one conversation is still its person). While the member index is partial, the server's counts
    /// and heroes decide.
    private static func otherPeople<Store: UnreadReading & ~Copyable>(
        of room: RoomId, own: UserId, facts: RoomFacts, requiringKnownCount: Bool = false, in store: borrowing Store
    ) throws(StoreFailure) -> OtherPeople
    {
        let set = try facts.members(of: room, in: store)
        let others = set.members.filter { $0.user != own }
        let current = Set(others.filter { $0.membership == .join || $0.membership == .invite }.map(\.user))
        let former = Set(others.filter { $0.membership == .leave || $0.membership == .ban }.map(\.user))
        guard case .partial = set.completeness, let hint = try summary(of: room, in: store), let joined = hint.joined else {
            if requiringKnownCount {
                guard case .complete = set.completeness else { return .none }
            }
            if case .complete = set.completeness, others.isEmpty, set.members.contains(where: { $0.user == own && $0.membership == .join }) {
                return .alone
            }
            return people(current: current, former: former)
        }
        // The server's counts include the account while it is joined or invited; never fewer than the index shows.
        let counted = max(Int(clamping: joined + (hint.invited ?? 0)) - 1, current.count)
        let heroes = hint.heroes.subtracting([own])
        switch counted {
        case 0:
            if former.isEmpty, heroes.isEmpty, joined == 1, (hint.invited ?? 0) == 0 {
                return .alone
            }
            return people(current: [], former: former.isEmpty ? heroes : former)
        case 1:
            return people(current: current.isEmpty ? heroes : current, former: [])
        default:
            let named = current.union(heroes)
            guard let lead = named.min(by: { $0.rawValue < $1.rawValue }) else {
                return .none
            }
            return .several(lead: lead, count: counted)
        }
    }

    /// `current` decides while it holds anyone; otherwise one former member is the person.
    private static func people(current: Set<UserId>, former: Set<UserId>) -> OtherPeople {
        let shown = current.isEmpty ? former : current
        let sorted = shown.sorted { $0.rawValue < $1.rawValue }
        switch sorted.count {
        case 0: return .none
        case 1: return current.isEmpty ? .former(sorted[0]) : .one(sorted[0])
        default: return current.isEmpty ? .none : .several(lead: sorted[0], count: sorted.count)
        }
    }

    /// The server's last summary of the room.
    private static func summary<Store: UnreadReading & ~Copyable>(of room: RoomId, in store: borrowing Store) throws(StoreFailure) -> ServerSummary? {
        guard case .interned(let nid) = try store.lookup(room), let row = try store.query(ServerSummaryQuery.ofRoom, nid).first else {
            return nil
        }
        let heroes = row.heroes.map { (try? JSONDocument.parse($0).root.elements()) ?? [] } ?? []
        return ServerSummary(heroes: Set(heroes.compactMap { try? UserId(json: $0) }), joined: row.joined, invited: row.invited)
    }
}

/// The server's summary as the face reads it.
private struct ServerSummary {
    /// `m.heroes`.
    let heroes: Set<UserId>
    /// `m.joined_member_count`, when sent.
    let joined: Int64?
    /// `m.invited_member_count`, when sent.
    let invited: Int64?
}

/// `m.heroes`, `m.joined_member_count` and `m.invited_member_count` as the server last sent them.
private enum ServerSummaryQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The summary.
    typealias Row = ServerSummaryRow

    /// The SQL.
    var sql: StaticString { "SELECT heroes, joined_count, invited_count FROM server_hint WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One `server_hint` row's summary columns.
private struct ServerSummaryRow: Sendable, SQLRowDecodable {
    /// `m.heroes`, a JSON array of user IDs, when sent.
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
