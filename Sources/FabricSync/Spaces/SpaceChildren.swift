package import FabricCore
package import FabricStore

/// The children a space shows, in spec order (DC 9.6): its displayed edges (child events and canonical
/// parents, never claims alone) sorted by `SpaceChildOrder`. The space browser and the room list's space
/// filter read it in one snapshot.
///
/// ```swift
/// let children = try SpaceChildren.ordered(of: space, in: snapshot)   // [!a, !b, ...]
/// ```
package enum SpaceChildren {
    /// The displayed children of `space` in spec order; empty for a room the store does not know.
    package static func ordered(of space: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomId] {
        guard case .interned(let nid) = try snapshot.lookup(space) else {
            return []
        }
        var keys: [SpaceChildOrder] = []
        for edge in try snapshot.query(SpaceEdgeQuery.ofParent, nid) where edge.isDisplayed {
            if case .interned(let child) = try snapshot.identifier(of: edge.child) {
                keys.append(SpaceChildOrder(order: edge.order, timestamp: edge.timestamp, room: child))
            }
        }
        return keys.sorted().map(\.room)
    }

    /// The rooms below `space` at any depth, from its closure, in room-ID order.
    package static func descendants(of space: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomId] {
        guard case .interned(let nid) = try snapshot.lookup(space) else {
            return []
        }
        var rooms: [RoomId] = []
        for row in try snapshot.query(SpaceClosureQuery.ofSpace, nid) {
            if case .interned(let room) = try snapshot.identifier(of: row.room) {
                rooms.append(room)
            }
        }
        return rooms.sorted()
    }
}
