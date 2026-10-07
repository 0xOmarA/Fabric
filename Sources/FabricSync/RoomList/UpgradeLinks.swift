internal import FabricStore

/// The tombstone links of the account's rooms, read once per `RoomListOrder.apply` to find every room whose
/// list entry depends on a changed room (DC 9.8).
///
/// A room's entry depends on its successor's membership and, for loop detection, on the successor links of
/// the rooms its chain passes through. So a change to room D can move the rooms whose successor is D (D's
/// membership decides whether they are superseded) and the other rooms of an upgrade loop through D (D's link
/// decides whether the loop closes and which room keeps the entry). A predecessor named only by D's
/// `m.room.create` but tombstoned elsewhere does not depend on D, and a room upstream of a loop it is not part
/// of depends only on its own successor's membership.
///
/// ```swift
/// let links = UpgradeLinks(try txn.query(ListUpgradeLinkQuery.all, NoBindings()))
/// for room in links.dependents(of: changed, chainLimit: 64) { ... }
/// ```
struct UpgradeLinks: Sendable {
    /// Each tombstoned room's successor.
    private let successors: [RoomNid: RoomNid]
    /// The rooms whose tombstone names each successor.
    private let predecessors: [RoomNid: [RoomNid]]

    /// The links of `rows`.
    init(_ rows: [UpgradeLinkRow]) {
        var successors: [RoomNid: RoomNid] = [:]
        var predecessors: [RoomNid: [RoomNid]] = [:]
        for row in rows {
            successors[row.room] = row.successor
            predecessors[row.successor, default: []].append(row.room)
        }
        self.successors = successors
        self.predecessors = predecessors
    }

    /// The changed rooms, the rooms whose successor is a changed room, and the rooms of every upgrade loop
    /// through a changed room that closes within `chainLimit` links.
    func dependents(of changed: Set<RoomNid>, chainLimit: Int) -> Set<RoomNid> {
        var rooms = changed
        for room in changed {
            rooms.formUnion(predecessors[room] ?? [])
            rooms.formUnion(loop(through: room, chainLimit: chainLimit))
        }
        return rooms
    }

    /// The rooms of the upgrade loop through `room`, empty when its successor chain does not return to it
    /// within `chainLimit` links.
    private func loop(through room: RoomNid, chainLimit: Int) -> [RoomNid] {
        var chain: [RoomNid] = [room]
        var next = successors[room]
        while let current = next, chain.count <= chainLimit {
            if current == room {
                return chain
            }
            guard !chain.contains(current) else {
                return []
            }
            chain.append(current)
            next = successors[current]
        }
        return []
    }
}
