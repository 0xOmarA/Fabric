package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore

/// The stored facts the main window's Conversation menu and toolbar read for the shown conversation (DESIGN.md 3.29,
/// CR-W14-24): the room's tags, whose `m.lowpriority` titles Move to Low Priority or Remove from Low Priority and whose
/// `m.favourite` titles Pin or Unpin, and whether the account could place a call there.
///
/// The call fact is 3.29's placing fact: exactly two joined members, the account's user one of them, counted from the
/// member state; and the account's power reaching the level of the type a call invite has on the wire (`m.room.encrypted`
/// in an encrypted room, since the server checks only that type, else `m.call.invite`), the level and the power read by
/// the room version's rules (`requiredLevel(toSend:as:)`, `effectivePower(of:creators:)`, a version 12 creator above
/// every level, a room without `m.room.power_levels` on the version's defaults).
///
/// ```swift
/// let tags = try ConversationMenuReads.tags(of: room, in: snapshot)
/// if case .placeable = try ConversationMenuReads.callPlacing(by: me, in: room, in: snapshot) { offerCalls() }
/// ```
package enum ConversationMenuReads {
    /// The room's stored tags (its `m.tag` room account data); none when it has no such document or one that does not
    /// parse.
    package static func tags<Store: UnreadReading & ~Copyable>(of room: RoomId, in store: borrowing Store) throws(StoreFailure) -> StoredRoomTags {
        guard case .interned(let nid) = try store.lookup(room), let bytes = try store.query(RoomAccountDataQuery.content, Parameters(nid, "m.tag")).first,
            let content = try? TagContent(json: JSONDocument.parse(bytes).root)
        else {
            return StoredRoomTags(names: [])
        }
        return StoredRoomTags(names: Set((content.tags ?? []).map(\.name)))
    }

    /// The orders `rooms` carry under `tag`, as numbers, read from each room's stored `m.tag`; a room without the tag or
    /// without an order adds nothing. Pin places a room after these (`PinOrder.appending(after:)`).
    package static func orders<Store: UnreadReading & ~Copyable>(under tag: TagName, of rooms: [RoomId], in store: borrowing Store) throws(StoreFailure)
        -> [Double]
    {
        var orders: [Double] = []
        for room in rooms {
            guard case .interned(let nid) = try store.lookup(room), let bytes = try store.query(RoomAccountDataQuery.content, Parameters(nid, "m.tag")).first,
                let content = try? TagContent(json: JSONDocument.parse(bytes).root),
                let order = content.tags?.first(where: { $0.name == tag })?.order
            else {
                continue
            }
            orders.append(order.double())
        }
        return orders
    }

    /// `rooms` with the order each carries under `tag`, in the tag's order: rooms with an order by it, then those
    /// without, as `room_tagging.md` sorts them. A room's place is kept when two rooms share an order.
    package static func ordered<Store: UnreadReading & ~Copyable>(under tag: TagName, of rooms: [RoomId], in store: borrowing Store) throws(StoreFailure)
        -> [OrderedTaggedRoom]
    {
        var found: [OrderedTaggedRoom] = []
        for room in rooms {
            var order: Double?
            if case .interned(let nid) = try store.lookup(room), let bytes = try store.query(RoomAccountDataQuery.content, Parameters(nid, "m.tag")).first,
                let content = try? TagContent(json: JSONDocument.parse(bytes).root)
            {
                order = content.tags?.first(where: { $0.name == tag })?.order?.double()
            }
            found.append(OrderedTaggedRoom(room: room, order: order))
        }
        return found.enumerated().sorted { left, right in
            switch (left.element.order, right.element.order) {
            case (.some(let a), .some(let b)) where a != b: a < b
            case (.some, .none): true
            case (.none, .some): false
            default: left.offset < right.offset
            }
        }.map(\.element)
    }

    /// What the conversation header shows of `room` (DESIGN.md C35): its topic, whether anyone may join it (the kind
    /// glyph follows the join rule, never encryption, [D40]), its joined members and their count, the names and
    /// pictures of the first joined members (the facepile's faces and a one-to-one conversation's person), how many ask
    /// to join, and whether it is encrypted.
    ///
    /// The count is the server's `m.joined_member_count` while the member list is partial (lazily loaded members), and
    /// the members counted once the list is complete, so it is the room's whole count either way (3.7.2).
    package static func header<Store: UnreadReading & ~Copyable>(of room: RoomId, for user: UserId, in store: borrowing Store) throws(StoreFailure)
        -> StoredHeaderFacts
    {
        let facts = RoomFacts(account: user)
        var topic: String?
        if case .content(let content) = try facts.state("m.room.topic", of: room, in: store), let text = try? content["topic"]?.string(), !text.isEmpty {
            topic = text
        }
        let access: StoredRoomAccess
        switch try facts.state("m.room.join_rules", of: room, in: store) {
        case .content(let content): access = StoredRoomAccess(joinRule: try? content["join_rule"]?.string())
        case .absent: access = .restricted
        }
        let set = try facts.members(of: room, in: store)
        let joined = set.members.filter { $0.membership == .join }.map(\.user)
        var count = joined.count
        if case .partial = set.completeness, case .interned(let nid) = try store.lookup(room),
            let hinted = try store.query(UnreadServerHintQuery.ofRoom, nid).first?.joined
        {
            count = max(Int(clamping: hinted), joined.count)
        }
        let encryption: StoredHeaderEncryption
        switch try facts.encryption(of: room, in: store) {
        case .encrypted: encryption = .encrypted
        case .unencrypted: encryption = .notEncrypted
        case .unknown: encryption = .settling
        }
        var profiles: [StoredHeaderMember] = []
        for user in joined.prefix(StoredHeaderFacts.profiled) {
            profiles.append(try profile(of: user, in: room, facts: facts, store: store))
        }
        let soleOther = try soleOtherJoined(in: room, besides: user, in: store)
        if let soleOther, !profiles.contains(where: { $0.user == soleOther }) {
            profiles.append(try profile(of: soleOther, in: room, facts: facts, store: store))
        }
        let asked = set.members.count { $0.membership == .knock }
        return StoredHeaderFacts(
            topic: topic, access: access, joinedMembers: joined, joinedCount: count, encryption: encryption, profiles: profiles, asked: asked,
            soleOther: soleOther)
    }

    /// The display name `user`'s current member event in `room` states and their picture by the one picture rule, for the
    /// person a conversation is drawn as (`ConversationFaces`).
    package static func memberProfile(of user: UserId, in room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> StoredHeaderMember {
        // The picture by the one picture rule of a person in a room (`RoomSummaryRead.memberAvatar`: the member event's,
        // the last one a person who left had, or the one stored for display of a sender only older history holds), so
        // the header and search show the picture the person's messages, the intro and the sidebar show.
        let current = try profile(of: user, in: room, facts: RoomFacts(account: user), store: snapshot)
        return StoredHeaderMember(user: user, name: current.name, avatar: try RoomSummaryRead.memberAvatar(of: user, in: room, snapshot: snapshot))
    }

    /// The display name and picture `user`'s current member event in `room` states.
    private static func profile<Store: UnreadReading & ~Copyable>(of user: UserId, in room: RoomId, facts: RoomFacts, store: borrowing Store)
        throws(StoreFailure) -> StoredHeaderMember
    {
        guard case .content(let content) = try facts.state(StateTypes.member, stateKey: user.rawValue, of: room, in: store) else {
            return StoredHeaderMember(user: user, name: nil, avatar: nil)
        }
        let name = (try? content["displayname"]?.string()).flatMap { $0.isEmpty ? nil : $0 }
        let avatar = (try? content["avatar_url"]?.string()).flatMap { try? MxcUri($0) }
        return StoredHeaderMember(user: user, name: name, avatar: avatar)
    }

    /// The room's joined member count, counted without reading the member index's rows: the index's joined members, or
    /// the server's `m.joined_member_count` while the index is partial (lazily loaded) and the server counted more.
    package static func joinedCount<Store: UnreadReading & ~Copyable>(of room: RoomId, in store: borrowing Store) throws(StoreFailure) -> Int {
        guard case .interned(let nid) = try store.lookup(room) else {
            return 0
        }
        let indexed = Int(clamping: try store.query(MemberCountsQuery.byRoom, Parameters(nid)).first?.joined ?? 0)
        if case .known(let meta) = try RoomMetaStore.presence(of: nid, in: store), case .complete = meta.memberCoverage {
            return indexed
        }
        guard let hinted = try store.query(UnreadServerHintQuery.ofRoom, nid).first?.joined else {
            return indexed
        }
        return max(Int(clamping: hinted), indexed)
    }

    /// Every room the account is joined to, whatever the list shows (Add Conversations… offers them all, 3.13.2).
    package static func joinedRooms<Store: UnreadReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> [RoomId] {
        try store.query(JoinedRoomIDsQuery.all, NoBindings()).compactMap { try? RoomId($0) }
    }

    /// The server's joined count of a one-to-one conversation: the person and the user.
    static let countedWithUser: Int64 = 2

    /// The one person joined to `room` besides `user`, where the room's joined members are that person and at most `user`
    /// (DC 9.5's one-to-one conversation). Read through the member index by membership, at most two rows, so a room of
    /// thousands costs what a room of two does.
    ///
    /// A complete member list answers alone: the index holds exactly one other joined member. A lazily loaded one holds
    /// only the member events of the timeline's senders, so it may hold one member of a group of five, or none of the
    /// other person of a one-to-one conversation. While it is partial, the server's `m.joined_member_count` decides: it
    /// must count that one person and `user`. A count is only ever stored from a joined room's summary, so it counts
    /// `user` whether or not `user` is still joined: a left room's section carries no summary, and the count of a
    /// conversation the user left is the one from when they were in it. The person is then the index's one other
    /// joined member, or, where the index holds none, the one person `m.heroes` names besides `user`. A partial list the
    /// server never counted falls back to the index.
    package static func soleOtherJoined<Store: UnreadReading & ~Copyable>(in room: RoomId, besides user: UserId, in store: borrowing Store) throws(StoreFailure)
        -> UserId?
    {
        guard case .interned(let nid) = try store.lookup(room) else {
            return nil
        }
        let others = try store.query(OtherJoinedQuery.firstTwo, Parameters(nid, user.rawValue)).compactMap { try? UserId($0) }
        guard others.count <= 1 else {
            return nil
        }
        if case .known(let meta) = try RoomMetaStore.presence(of: nid, in: store), case .complete = meta.memberCoverage {
            return others.first
        }
        guard let hint = try store.query(PeerHintQuery.ofRoom, nid).first, let joined = hint.joined else {
            return others.first
        }
        guard joined == Self.countedWithUser else {
            return nil
        }
        if let other = others.first {
            return other
        }
        let heroes = hint.heroes.map { (try? JSONDocument.parse($0).root.elements()) ?? [] } ?? []
        let named = Set(heroes.compactMap { try? UserId(json: $0) }).subtracting([user])
        return named.count == 1 ? named.first : nil
    }

    /// The rooms of the account tagged `tag`, from every room's stored `m.tag`, whatever the list shows: Pin places a
    /// new favourite after all of them, hidden by the list's view or scope or beyond its first page included (3.4.5).
    package static func rooms<Store: UnreadReading & ~Copyable>(taggedWith tag: TagName, in store: borrowing Store) throws(StoreFailure) -> [RoomId] {
        var found: [RoomId] = []
        for bytes in try store.query(TagDocumentsQuery.all, NoBindings()) {
            guard let content = try? TagContent(json: JSONDocument.parse(bytes.content).root), content.tags?.contains(where: { $0.name == tag }) == true,
                let room = try? RoomId(bytes.room)
            else {
                continue
            }
            found.append(room)
        }
        return found
    }

    /// Whether `user` could place a call in `room` now, by 3.29's placing fact.
    package static func callPlacing<Store: UnreadReading & ~Copyable>(by user: UserId, in room: RoomId, in store: borrowing Store) throws(StoreFailure)
        -> CallPlacing
    {
        let facts = RoomFacts(account: user)
        let joined = try facts.members(of: room, in: store).members.filter { $0.membership == .join }.map(\.user)
        guard joined.count == 2, joined.contains(user) else {
            return .refused(.notTwoMembers)
        }
        guard case .interned(let nid) = try store.lookup(room) else {
            return .unknown
        }
        let wire: String
        switch try facts.encryption(of: room, in: store) {
        case .encrypted: wire = "m.room.encrypted"
        case .unencrypted: wire = "m.call.invite"
        case .unknown: return .unknown
        }
        guard let create = try StoredStateEvent.read(StateTypes.create, room: nid, in: store),
            case .some(.known(let version)) = StateValidationRules.version(of: create.content),
            let sender = try? create.root.decode(UserId.self, at: "sender"),
            let creators = try? version.rules.creators(createSender: sender, content: create.content),
            let type = try? EventType(wire)
        else {
            return .unknown
        }
        let levels: RoomPowerLevels
        if let power = try StoredStateEvent.read(StateTypes.powerLevels, room: nid, in: store) {
            guard let read = try? version.rules.powerLevels(from: power.content, creators: creators) else {
                return .unknown
            }
            levels = read
        } else {
            levels = version.rules.powerLevelsWithoutEvent()
        }
        guard levels.effectivePower(of: user, creators: creators).satisfies(levels.requiredLevel(toSend: type, as: .message)) else {
            return .refused(.belowSendLevel)
        }
        guard let peer = joined.first(where: { $0 != user }) else {
            return .refused(.notTwoMembers)
        }
        return .placeable(peer: peer)
    }
}

/// What the conversation header reads of a room.
package struct StoredHeaderFacts: Sendable, Equatable {
    /// The topic, if the room has one.
    package let topic: String?
    /// Who may join.
    package let access: StoredRoomAccess
    /// The joined members, in the member index's order.
    package let joinedMembers: [UserId]
    /// The joined member count: the server's `m.joined_member_count` while the member list is partial.
    package let joinedCount: Int
    /// Whether the room is encrypted, as settled so far.
    package let encryption: StoredHeaderEncryption
    /// The names and pictures of the first `profiled` joined members, in `joinedMembers`' order: enough for three faces
    /// leaving the user out, and for a one-to-one conversation's person.
    package let profiles: [StoredHeaderMember]
    /// The members asking to join (`knock`).
    package let asked: Int
    /// The other person of a one-to-one conversation, by `ConversationMenuReads.soleOtherJoined`'s rule, the one the
    /// details open by: the index alone once the member list is complete, the server's joined count while it is
    /// partial. Nil for a room of more than the user and one other.
    package let soleOther: UserId?

    /// How many joined members' profiles are read.
    package static let profiled = 4

    /// Facts as read; the count is the members' unless given.
    package init(
        topic: String?, access: StoredRoomAccess, joinedMembers: [UserId], joinedCount: Int? = nil, encryption: StoredHeaderEncryption,
        profiles: [StoredHeaderMember] = [], asked: Int = 0, soleOther: UserId? = nil
    ) {
        self.soleOther = soleOther
        self.topic = topic
        self.access = access
        self.joinedMembers = joinedMembers
        self.joinedCount = joinedCount ?? joinedMembers.count
        self.encryption = encryption
        self.profiles = profiles
        self.asked = asked
    }

    /// The profile read of `user`, or one with neither name nor picture.
    package func profile(of user: UserId) -> StoredHeaderMember {
        profiles.first { $0.user == user } ?? StoredHeaderMember(user: user, name: nil, avatar: nil)
    }
}

/// A member as the header draws them: the display name and picture their member event states.
package struct StoredHeaderMember: Sendable, Equatable {
    /// The member.
    package let user: UserId
    /// `displayname`, unless empty or absent.
    package let name: String?
    /// `avatar_url`, when it is an `mxc:` URI.
    package let avatar: MxcUri?

    /// A member from its parts.
    package init(user: UserId, name: String?, avatar: MxcUri?) {
        self.user = user
        self.name = name
        self.avatar = avatar
    }
}

/// A tagged room with its order under the tag, if it has one.
package struct OrderedTaggedRoom: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its order under the tag.
    package let order: Double?

    /// `room` at `order`.
    package init(room: RoomId, order: Double?) {
        self.room = room
        self.order = order
    }
}

/// Who may join a room, by its `m.room.join_rules` (3.7.1's kind rule).
package enum StoredRoomAccess: Sendable, Equatable {
    /// Anyone, or anyone in the allowed spaces, may join without asking: `public` or `restricted`.
    case anyone
    /// People must be invited or ask: `invite`, `knock`, `knock_restricted`, `private`, any other value, or none
    /// stored (invite is the default).
    case restricted

    /// The access a `join_rule` value gives.
    package init(joinRule: String?) {
        switch joinRule {
        case "public", "restricted": self = .anyone
        default: self = .restricted
        }
    }
}

/// Every room's stored `m.tag` room account data, with the room's ID.
enum TagDocumentsQuery: StoreQuery {
    /// Every room with an `m.tag` document.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The room and its document.
    typealias Row = TagDocumentRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, d.content FROM account_data AS d JOIN room_ref AS r ON r.room_nid = d.room_nid WHERE d.scope = 2 AND d.type = 'm.tag'
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One room's `m.tag` document.
struct TagDocumentRow: Sendable, SQLRowDecodable {
    /// The room ID.
    let room: String
    /// The document's bytes.
    let content: [UInt8]

    /// Decodes `room_id, content`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.text(0)
        content = try row.blob(1)
    }
}

/// A room's encryption as the header's badge reads it (3.14.3's settling rule).
package enum StoredHeaderEncryption: Sendable, Equatable {
    /// `m.room.encryption` was seen.
    case encrypted
    /// A complete snapshot showed none.
    case notEncrypted
    /// Not settled yet: the badge waits.
    case settling
}

/// A room's stored tags.
package struct StoredRoomTags: Sendable, Equatable {
    /// The tag names.
    package let names: Set<TagName>

    /// Tags of `names`.
    package init(names: Set<TagName>) {
        self.names = names
    }

    /// Whether the room carries `tag`.
    package func contains(_ tag: TagName) -> Bool {
        names.contains(tag)
    }
}

/// Whether a call can be placed in a room.
package enum CallPlacing: Sendable, Equatable {
    /// It can, to `peer`.
    case placeable(peer: UserId)
    /// It cannot, for `reason`.
    case refused(CallPlacingRefusal)
    /// The room's state does not tell yet.
    case unknown
}

/// Why a call cannot be placed.
package enum CallPlacingRefusal: Sendable, Equatable {
    /// The room does not have exactly two joined members, the user one of them.
    case notTwoMembers
    /// The user's power is below the level of the invite's type on the wire.
    case belowSendLevel
}

/// A room's joined members other than one user, at most two, through the member index by membership.
private enum OtherJoinedQuery: StoreQuery {
    /// The first two.
    case firstTwo

    /// The room and the user left out.
    typealias Bindings = Parameters<RoomNid, String>
    /// A member's user ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT user_id FROM room_member WHERE room_nid = ?1 AND membership = 1 AND user_id != ?2 ORDER BY user_id LIMIT 2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The server's summary of a room: `m.heroes` and `m.joined_member_count`, as last sent (`soleOtherJoined`).
private enum PeerHintQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The summary.
    typealias Row = PeerHint

    /// The SQL.
    var sql: StaticString { "SELECT heroes, joined_count FROM server_hint WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// `m.heroes` and `m.joined_member_count` as the server last sent them.
private struct PeerHint: Sendable, SQLRowDecodable {
    /// `m.heroes`, a JSON array of user IDs, when sent.
    let heroes: [UInt8]?
    /// `m.joined_member_count`, when sent.
    let joined: Int64?

    /// Decodes `heroes, joined_count`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        heroes = try row.optionalBlob(0)
        joined = try row.optionalInt64(1)
    }
}

/// The rooms the store holds as joined.
private enum JoinedRoomIDsQuery: StoreQuery {
    /// Every joined room.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT r.room_id FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE m.own_membership = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
