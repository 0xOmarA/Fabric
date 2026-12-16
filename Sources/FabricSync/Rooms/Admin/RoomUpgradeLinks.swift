package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// The links of one room to the rooms of its upgrade chain, read from its current state (DC 9.8; `room_upgrades.md`
/// lines 11 to 23; the A32 repairs R040 and R085): the successor its valid `m.room.tombstone` names, with the
/// tombstone's sender, and the predecessor its `m.room.create` names, with the create event's sender. "When joining a
/// room using the room ID in an `m.room.tombstone` event or `predecessor` field on `m.room.create`, clients SHOULD parse
/// the event `sender` and use the resulting server name as a `via` parameter": each link carries that server as its
/// `via`.
///
/// The reader takes the state rows, not the summary, so the summary pipeline is untouched; a tombstone whose
/// `replacement_room` is not a valid room ID, and a link that names the room itself, give no link.
///
/// ```swift
/// let links = try RoomUpgradeLinks.read(room, account: me, in: snapshot)
/// if let successor = links.successor, !successor.isJoined { offerJoin(successor.room, via: successor.via) }
/// ```
package struct RoomUpgradeLinks: Sendable, Equatable {
    /// The room that replaced this one.
    package let successor: SuccessorLink?
    /// The room this one replaced.
    package let predecessor: PredecessorLink?

    /// Links from their parts.
    package init(successor: SuccessorLink?, predecessor: PredecessorLink?) {
        self.successor = successor
        self.predecessor = predecessor
    }

    /// The links of `room` as the store holds its state, the memberships read for `account`.
    package static func read<T: RoomStateQuerying & ~Copyable>(_ room: RoomId, account: UserId, in txn: borrowing T) throws(StoreFailure)
        -> RoomUpgradeLinks
    {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return RoomUpgradeLinks(successor: nil, predecessor: nil)
        }
        let facts = RoomFacts(account: account)
        var successor: SuccessorLink?
        if let tombstone = try StateEventRead.event("m.room.tombstone", of: nid, in: txn), let sender = tombstone.sender,
            let content = try? TombstoneContent(json: tombstone.content), content.replacementRoom != room
        {
            successor = SuccessorLink(
                room: content.replacementRoom, tombstoneSender: sender, body: content.body, tombstone: tombstone.id,
                membership: try facts.ownMembership(of: content.replacementRoom, in: txn))
        }
        var predecessor: PredecessorLink?
        if let create = try StateEventRead.event("m.room.create", of: nid, in: txn), let sender = create.sender,
            let content = try? RoomCreateContent(json: create.content), let named = content.predecessor, named.roomId != room
        {
            predecessor = PredecessorLink(
                room: named.roomId, createSender: sender, target: try target(of: named, in: txn),
                membership: try facts.ownMembership(of: named.roomId, in: txn))
        }
        return RoomUpgradeLinks(successor: successor, predecessor: predecessor)
    }

    /// Where opening the predecessor lands: `predecessor.event_id` when the create event names it; otherwise, as
    /// `m.room.create` asks ("If not set, clients SHOULD search for the `m.room.tombstone` state event to navigate
    /// to"), the old room's tombstone in the state the store holds for it; failing both, its live end.
    private static func target<T: RoomStateQuerying & ~Copyable>(of predecessor: RoomPredecessor, in txn: borrowing T) throws(StoreFailure)
        -> PredecessorTarget
    {
        if let event = predecessor.eventId {
            return .event(event)
        }
        guard case .interned(let old) = try txn.lookup(predecessor.roomId), let tombstone = try StateEventRead.event("m.room.tombstone", of: old, in: txn),
            let id = tombstone.id
        else {
            return .liveEnd
        }
        return .tombstone(id)
    }
}

/// The room a tombstone names as the replacement.
package struct SuccessorLink: Sendable, Equatable {
    /// The replacement room (`replacement_room`).
    package let room: RoomId
    /// The tombstone's sender, whose server holds the new room.
    package let tombstoneSender: UserId
    /// The tombstone's message.
    package let body: String
    /// The tombstone event, when its stored form names it.
    package let tombstone: EventId?
    /// The account's membership of the new room as the store holds it.
    package let membership: Knowledge<OwnMembershipFact>

    /// A link from its parts.
    package init(room: RoomId, tombstoneSender: UserId, body: String, tombstone: EventId?, membership: Knowledge<OwnMembershipFact>) {
        self.room = room
        self.tombstoneSender = tombstoneSender
        self.body = body
        self.tombstone = tombstone
        self.membership = membership
    }

    /// The servers a join of the new room goes through: the tombstone sender's.
    package var via: [ServerName] {
        [tombstoneSender.server]
    }

    /// Whether the account is joined to the new room.
    package var isJoined: Bool {
        if case .known(.joined) = membership {
            return true
        }
        return false
    }
}

/// The room a create event names as its predecessor.
package struct PredecessorLink: Sendable, Equatable {
    /// The old room (`predecessor.room_id`).
    package let room: RoomId
    /// The create event's sender, whose server holds the old room.
    package let createSender: UserId
    /// Where opening the old room lands.
    package let target: PredecessorTarget
    /// The account's membership of the old room as the store holds it (left, banned, or never seen included).
    package let membership: Knowledge<OwnMembershipFact>

    /// A link from its parts.
    package init(room: RoomId, createSender: UserId, target: PredecessorTarget, membership: Knowledge<OwnMembershipFact>) {
        self.room = room
        self.createSender = createSender
        self.target = target
        self.membership = membership
    }

    /// The servers a join of the old room goes through: the create sender's.
    package var via: [ServerName] {
        [createSender.server]
    }

    /// Whether the account is joined to the old room, which then opens with no request even while the room list hides
    /// it behind its successor.
    package var isJoined: Bool {
        if case .known(.joined) = membership {
            return true
        }
        return false
    }
}

/// Where the old room opens.
package enum PredecessorTarget: Sendable, Equatable {
    /// At `predecessor.event_id`, which the create event names (deprecated in the spec, still honoured).
    case event(EventId)
    /// At the old room's `m.room.tombstone`, found in the state the store holds for it.
    case tombstone(EventId)
    /// At its live end: the store holds neither.
    case liveEnd
}

/// One state event of a room with its sender and ID, read from the stored bytes of the key in effect; a key whose
/// content is invalid reads as absent (C47).
struct StateEventRead: Sendable {
    /// The event's content object.
    let content: JSONView
    /// Its sender, when the stored form carries a valid one.
    let sender: UserId?
    /// Its ID, when the stored form carries one.
    let id: EventId?

    /// The event in effect at `type` with state key `""` in `room`, or nil when there is none or it is invalid.
    static func event<T: RoomStateQuerying & ~Copyable>(_ type: String, of room: RoomNid, in txn: borrowing T) throws(StoreFailure) -> StateEventRead? {
        guard let row = try txn.query(RoomStateSQL.contentByKey, Parameters(room, type, "")).first, let content = try row.validContent() else {
            return nil
        }
        let root = try StoredEventBytes(bytes: row.raw).root()
        return StateEventRead(content: content, sender: try? root.decode(UserId.self, at: "sender"), id: try? root.decode(EventId.self, at: "event_id"))
    }
}
