package import FabricCore
package import FabricStore

/// Whether a message that arrived in clear came into a conversation this Mac knows to be encrypted (A1 of the hostile
/// input audit; the lead's decision of 2026-11-16): the timeline row, the room list's preview, the notification and a
/// connected program all say "Not encrypted" for it, and only for it.
///
/// A message is marked when it arrived in clear, is a message a person reads (`markedTypes`), and either
///
/// - stands after the room's encryption event in the room's order (`timeline_item`, the same sequence, a later key),
/// - or relates to an encrypted message (a reply or an edit in clear to one), wherever it stands,
/// - or stands where this Mac cannot tell (the encryption event or the message has no place in the room's order, or
///   they stand in different sequences, or the room is expected encrypted and its encryption event was never seen):
///   the safe side.
///
/// A message from before the room became encrypted was sent in a conversation that was not encrypted and stays
/// unmarked: the encryption line says so once ("Earlier messages are not encrypted."). The spec's clear parts of an
/// encrypted room never carry a mark: state events, removals (`m.room.redaction`), a reaction's relation, and every
/// type outside `markedTypes`.
///
/// ```swift
/// let room = try ClearArrival.room(nid, in: snapshot)       // once per read of the room
/// if try room.marks(event, type: "m.room.message", stateKey: .absent, relation: .none, in: snapshot) { ... }
/// ```
package enum ClearArrival {
    /// The types whose clear copy in an encrypted room is marked: the messages a person reads.
    package static let markedTypes: Set<String> = ["m.room.message", "m.sticker", "m.poll.start"]

    /// What this Mac knows of `room`'s encryption, read once for any number of its events.
    package static func room<T: RoomStateQuerying & ~Copyable>(_ room: RoomNid, in txn: borrowing T) throws(StoreFailure) -> ClearArrivalRoom {
        switch try RoomEncryptionStore.encryption(of: room, in: txn) {
        case .encrypted(let settings, _):
            let slot = try txn.query(EventSlotQuery.ofEvent, settings.event).first
            return ClearArrivalRoom(encryption: .encrypted(since: slot.map { ClearArrivalPlace(sequence: $0.sequence, order: $0.order) }))
        case .unknown, .unencrypted:
            return ClearArrivalRoom(encryption: try ExpectedEncryption.isExpected(room, in: txn) ? .expected : .notEncrypted)
        }
    }

    /// What a clear event's relation points at: `toEncrypted` when `target` (the event an edit replaces, or the one a
    /// reply quotes) is stored and came encrypted.
    package static func relation<T: RelationsReading & ~Copyable>(to target: EventId?, in snapshot: borrowing T) throws(StoreFailure)
        -> ClearArrivalRelation
    {
        guard let target, case .interned(let reference) = try snapshot.lookup(target),
            let stored = try snapshot.query(RelationEventQuery.byNid, reference.nid).first, stored.type == "m.room.encrypted"
        else {
            return .none
        }
        return .toEncrypted
    }

    /// The rooms this Mac expects encrypted (it created them or was invited to them as encrypted), read once for a page of
    /// rooms: a few rows, one per such room, never one statement per row of the page.
    package static func expectedRooms(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Set<RoomId> {
        Set(try snapshot.query(ExpectedRoomsQuery.all, NoBindings()).compactMap { try? RoomId($0) })
    }

    /// `room` as a page of rooms reads it (the room list): its encryption from what its summary row already carries
    /// (`display`) and `expected`, read once for the page (`expectedRooms`); only an encrypted room reads more, the place of
    /// its encryption event, which its latest message is compared with.
    package static func room(
        _ room: RoomId, display: EncryptionDisplay, expected: Set<RoomId>, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ClearArrivalRoom {
        switch display {
        case .encrypted, .encryptedDowngradeWarning:
            return try self.room(room, in: snapshot)
        case .unknown, .unencrypted:
            return ClearArrivalRoom(encryption: expected.contains(room) ? .expected : .notEncrypted)
        }
    }

    /// `room` by its ID; a room this store never interned is not known encrypted.
    package static func room<T: RoomStateQuerying & ~Copyable>(_ room: RoomId, in txn: borrowing T) throws(StoreFailure) -> ClearArrivalRoom {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return ClearArrivalRoom(encryption: .notEncrypted)
        }
        return try self.room(nid, in: txn)
    }
}

/// A room's encryption as `ClearArrival` reads it.
package struct ClearArrivalRoom: Sendable, Equatable {
    /// The room's encryption.
    package let encryption: ClearArrivalEncryption

    /// A room whose encryption is `encryption` (tests, and readers that already know it).
    package init(encryption: ClearArrivalEncryption) {
        self.encryption = encryption
    }

    /// Whether the clear event `event` of `type` (a state event when `stateKey` is present), relating as `relation`
    /// says, carries the "Not encrypted" mark.
    package func marks<T: RoomStateQuerying & ~Copyable>(
        _ event: EventNid, type: String, stateKey: ClearArrivalStateKey, relation: ClearArrivalRelation, in txn: borrowing T
    ) throws(StoreFailure) -> Bool {
        guard case .absent = stateKey, ClearArrival.markedTypes.contains(type) else {
            return false
        }
        switch encryption {
        case .notEncrypted:
            return false
        case .expected:
            return true
        case .encrypted(let since):
            if case .toEncrypted = relation {
                return true
            }
            guard let since, let slot = try txn.query(EventSlotQuery.ofEvent, event).first, slot.sequence == since.sequence else {
                return true
            }
            return slot.order > since.order
        }
    }

    /// Whether the room is known encrypted (or expected to be): a message in clear in it may be marked.
    package var isEncrypted: Bool {
        switch encryption {
        case .notEncrypted: false
        case .expected, .encrypted: true
        }
    }
}

/// Whether a message carries the "Not encrypted" mark, as a program reads it.
package enum ClearArrivalMark: Sendable, Hashable {
    /// It does not: it came encrypted, or in a conversation not known encrypted, or before encryption was turned on.
    case unmarked
    /// It arrived in clear in a conversation this Mac knows to be encrypted (`ClearArrival`).
    case notEncrypted
}

/// A room's encryption, for marking.
package enum ClearArrivalEncryption: Sendable, Equatable {
    /// Not known encrypted, and not expected to be: nothing in it is marked.
    case notEncrypted
    /// This Mac created the room encrypted or was invited to it as encrypted, and has not seen its encryption event.
    case expected
    /// Encrypted since its encryption event, which stands at this place of the room's order, or at no place known here.
    case encrypted(since: ClearArrivalPlace?)
}

/// An event's place in the room's order.
package struct ClearArrivalPlace: Sendable, Equatable {
    /// The sequence holding it.
    package let sequence: SequenceID
    /// Its key there.
    package let order: OrderKey
}

/// Whether an event is a state event.
package enum ClearArrivalStateKey: Sendable, Equatable {
    /// Its envelope has no state key.
    case absent
    /// Its envelope has one.
    case present
}

/// What a clear event relates to, as far as its mark cares.
package enum ClearArrivalRelation: Sendable, Equatable {
    /// Nothing encrypted: no relation, or one to a clear event.
    case none
    /// A reply or an edit to an encrypted message.
    case toEncrypted
}

/// The rooms expected encrypted, by ID: a scan of `room_expected_encryption`, which holds one row per room the account
/// created or was invited to as encrypted, each joined to its ID by primary key (`CROSS JOIN` keeps that order: the walk never covers every room).
enum ExpectedRoomsQuery: StoreQuery {
    /// Every expected room.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT r.room_id FROM room_expected_encryption AS x CROSS JOIN room_ref AS r ON r.room_nid = x.room_nid"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
