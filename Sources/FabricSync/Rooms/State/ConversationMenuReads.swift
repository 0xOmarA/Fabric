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

    /// What the conversation header shows of `room` (DESIGN.md C35): its topic, whether anyone may join it (the kind
    /// glyph follows the join rule, never encryption, [D40]), its joined member count and whether it is encrypted.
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
        case .content(let content): access = (try? content["join_rule"]?.string()) == "public" ? .anyone : .restricted
        case .absent: access = .restricted
        }
        let joined = try facts.members(of: room, in: store).members.filter { $0.membership == .join }
        let encryption: StoredHeaderEncryption
        switch try facts.encryption(of: room, in: store) {
        case .encrypted: encryption = .encrypted
        case .unencrypted: encryption = .notEncrypted
        case .unknown: encryption = .settling
        }
        return StoredHeaderFacts(topic: topic, access: access, joinedMembers: joined.map(\.user), encryption: encryption)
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
    /// Whether the room is encrypted, as settled so far.
    package let encryption: StoredHeaderEncryption

    /// Facts as read.
    package init(topic: String?, access: StoredRoomAccess, joinedMembers: [UserId], encryption: StoredHeaderEncryption) {
        self.topic = topic
        self.access = access
        self.joinedMembers = joinedMembers
        self.encryption = encryption
    }
}

/// Who may join a room, by its `m.room.join_rules`.
package enum StoredRoomAccess: Sendable, Equatable {
    /// `public`.
    case anyone
    /// Any other rule, or none stored (invite is the default).
    case restricted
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
