package import FabricCore
package import FabricStore

/// What the summary, room-list and space formulas read through: the writer's transaction (incremental
/// `apply`, `rebuild`) or a reader's snapshot (the audit's `digest`, repositories).
///
/// One set of per-room formulas serves every path (DC 4.1), so they are generic over this protocol instead
/// of being written twice. It adds to the relations and room-state readers the two lookups the summary needs
/// beyond them: user IDs behind integers (hero and member names) and room references, which a write
/// transaction interns (a predecessor or successor the store has not seen yet) and a snapshot only looks up.
///
/// ```swift
/// func name<Store: SummaryReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> String { ... }
/// ```
package protocol SummaryReading: RelationsReading, RoomStateQuerying, ~Copyable {
    /// The user ID behind an integer.
    func identifier(of user: UserNid) throws(StoreFailure) -> InternLookup<UserId>
    /// Whether the user ID is interned.
    func lookup(_ user: UserId) throws(StoreFailure) -> InternLookup<UserNid>
    /// A room named by state (a predecessor or a tombstone's replacement): interned when the store may
    /// write, looked up otherwise.
    func roomReference(_ room: RoomId) throws(StoreFailure) -> RoomReference
}

/// The writer's transaction interns rooms named by state, so a written summary always names an integer.
extension WriteTransaction: SummaryReading {
    /// Interns `room` if needed (bookkeeping, no dirty mark).
    package func roomReference(_ room: RoomId) throws(StoreFailure) -> RoomReference {
        .interned(try intern(room))
    }
}

/// A reader's snapshot never writes: a room it has not interned stays `notInterned`.
extension ReadTransaction: SummaryReading {
    /// Looks `room` up without interning it.
    package func roomReference(_ room: RoomId) throws(StoreFailure) -> RoomReference {
        switch try lookup(room) {
        case .interned(let nid): .interned(nid)
        case .notInterned: .notInterned(room)
        }
    }
}

/// A room named by another room's state, as one reader sees it.
///
/// A write transaction always produces `interned`; `notInterned` exists only in snapshots, where it makes a
/// digest differ from the stored row (which always names an integer), which is what the audit must report.
package enum RoomReference: Sendable, Hashable {
    /// The room's integer.
    case interned(RoomNid)
    /// The snapshot holds no integer for the room.
    case notInterned(RoomId)
}
