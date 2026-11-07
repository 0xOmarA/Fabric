package import FabricCore

/// The integer that stands for one interned identifier in every other table (backbone 8.5, DC 2.5).
///
/// `room_nid`, `user_nid` and `event_nid` are rowids of `room_ref`, `user_ref` and `event_ref`, so they are
/// positive; the kind parameter keeps a room's integer from being bound where an event's is expected.
///
/// ```swift
/// let room: RoomNid = try txn.intern(roomID)
/// try txn.execute(MetaStatement.insert, Parameters(room, ...), effect: .changes([.membership: [.room(roomID)]]))
/// ```
package struct InternedID<Kind: InternedKind>: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The rowid.
    package let value: Int64

    /// Validates a rowid read from storage.
    package init(_ value: Int64) throws(InternedIDError) {
        guard value > 0 else {
            throw .notPositive(value)
        }
        self.value = value
    }

    /// Orders by rowid, which is the order of first interning.
    package static func < (lhs: InternedID, rhs: InternedID) -> Bool { lhs.value < rhs.value }

    /// The kind and the number, such as `room#12`; numbers reveal nothing about identifiers and log `.public`.
    package var description: String { "\(Kind.label)#\(value)" }
}

/// What an interned integer stands for: the identifier type and its `*_ref` table.
package protocol InternedKind: Sendable, Hashable {
    /// The identifier interned.
    associatedtype Identifier: ByteIdentified & SQLBindable
    /// A short label for descriptions.
    static var label: String { get }
}

/// Room IDs, interned in `room_ref`.
package enum InternedRoom: InternedKind {
    /// Room IDs.
    package typealias Identifier = RoomId
    /// `room`.
    package static let label = "room"
}

/// User IDs, interned in `user_ref`.
package enum InternedUser: InternedKind {
    /// User IDs.
    package typealias Identifier = UserId
    /// `user`.
    package static let label = "user"
}

/// Event IDs, interned in `event_ref` with the room they were received in.
package enum InternedEvent: InternedKind {
    /// Event IDs.
    package typealias Identifier = EventId
    /// `event`.
    package static let label = "event"
}

/// `room_ref.room_nid`.
package typealias RoomNid = InternedID<InternedRoom>
/// `user_ref.user_nid`.
package typealias UserNid = InternedID<InternedUser>
/// `event_ref.event_nid`.
package typealias EventNid = InternedID<InternedEvent>

extension InternedID: SQLBindable {
    /// Binds the rowid.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(value)
    }
}

extension InternedID: SQLRowDecodable {
    /// Decodes a one-column row; a non-positive value is `corruptRow(.outOfRange)`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let raw = try row.int64(0)
        do {
            self = try InternedID(raw)
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}

/// An event's interned integer with the container room it was first received in (DC 3.1, 6.4).
///
/// The container is recorded once: an event ID that arrives again in another room keeps its first container,
/// and the caller compares `container` with the room it is applying to decide what the second arrival means.
package struct EventReference: Sendable, Hashable {
    /// The event's integer.
    package let nid: EventNid
    /// The room the event was first received in.
    package let container: RoomNid
}

/// Whether an identifier, or the identifier behind an integer, is interned in this store.
///
/// Returned instead of an `Optional` (backbone 5.5): `notInterned` is an answer about this store, never a
/// failure to read it.
package enum InternLookup<Value: Sendable & Hashable>: Sendable, Hashable {
    /// The store holds it.
    case interned(Value)
    /// The store has never interned it (or evicted it, DC 16).
    case notInterned

    /// The rows the lookup read, for the store's read tally (`StoreReadWork`).
    var rowsRead: Int {
        switch self {
        case .interned: 1
        case .notInterned: 0
        }
    }
}

/// Why a stored integer is not an interned ID.
package enum InternedIDError: Error, Sendable, Equatable {
    /// Rowids of `*_ref` tables are positive.
    case notPositive(Int64)
}
