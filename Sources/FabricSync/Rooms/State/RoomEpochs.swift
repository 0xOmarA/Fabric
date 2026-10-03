package import FabricCore

/// How many times the user entered an active membership (joined, invited or knocked) in one room: the
/// `room_meta.membership_epoch` column (DC 9.1).
///
/// Work that belongs to one membership (a timeline sequence, a state refresh) records the epoch it started in
/// and is discarded when the epoch moved on, so a rejoin never mixes state or history of the previous
/// membership into the current one (sync report mode 10). DC 1.1 places the epoch types in FabricCore; that
/// target is frozen and W2.6 owns only FabricSync's room state folder, so they live beside their one writer.
///
/// ```swift
/// let next = try meta.membershipEpoch.next()   // on a transition into joined, invited or knocked
/// ```
package struct MembershipEpoch: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The counter value; zero before the first active membership.
    package let value: Int64

    /// Validates a value read from storage.
    package init(_ value: Int64) throws(CounterError) {
        guard value >= 0 else {
            throw .negative(value)
        }
        self.value = value
    }

    /// The epoch of a room the store has never seen.
    package static let initial = MembershipEpoch(validated: 0)

    /// The epoch after one more transition into an active membership.
    package func next() throws(CounterError) -> MembershipEpoch {
        guard value < Int64.max else {
            throw .exhausted
        }
        return MembershipEpoch(validated: value + 1)
    }

    /// Orders by value.
    package static func < (lhs: MembershipEpoch, rhs: MembershipEpoch) -> Bool { lhs.value < rhs.value }

    /// The decimal value; epochs reveal nothing about the room and log `.public`.
    package var description: String { String(value) }

    /// Wraps a value known to be valid.
    private init(validated value: Int64) {
        self.value = value
    }
}

/// The room's work generation: the `room_meta.room_epoch` column (backbone 6.3, DC 3.2).
///
/// It moves on every membership epoch change, every continuity loss and every repair; per-room work in flight
/// (a member fetch, a repair chunk, a state refresh) checks it before applying and is discarded as stale when
/// it moved (Law 19).
///
/// ```swift
/// guard try meta.roomEpoch == capturedEpoch else { return .discardedStale }
/// ```
package struct RoomEpoch: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The counter value; zero for a room the store has just seen.
    package let value: Int64

    /// Validates a value read from storage.
    package init(_ value: Int64) throws(CounterError) {
        guard value >= 0 else {
            throw .negative(value)
        }
        self.value = value
    }

    /// The epoch of a room the store has never seen.
    package static let initial = RoomEpoch(validated: 0)

    /// The epoch after one more invalidation of the room's work.
    package func next() throws(CounterError) -> RoomEpoch {
        guard value < Int64.max else {
            throw .exhausted
        }
        return RoomEpoch(validated: value + 1)
    }

    /// Orders by value.
    package static func < (lhs: RoomEpoch, rhs: RoomEpoch) -> Bool { lhs.value < rhs.value }

    /// The decimal value; epochs reveal nothing about the room and log `.public`.
    package var description: String { String(value) }

    /// Wraps a value known to be valid.
    private init(validated value: Int64) {
        self.value = value
    }
}
