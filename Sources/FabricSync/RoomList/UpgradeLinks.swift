internal import FabricStore

/// The tombstone links that lead to the changed rooms of one `RoomListOrder.apply`, followed backwards from those
/// rooms to find every room whose list entry depends on one of them (DC 9.8).
///
/// A room's entry depends on its successor's membership and, for loop detection, on the successor links of
/// every room its chain passes through within `chainLimit` links. So a change to room D can move every room
/// whose chain reaches D: D's transitive predecessors. The walk runs over the links as they are after the
/// commit, which is enough: a room whose chain reached D before the commit but no longer does lost that path
/// at a room whose own link changed, and the unchanged links up to that room keep it a predecessor of that
/// changed room. That covers both closing a loop and breaking one at any of its rooms. A predecessor named
/// only by D's `m.room.create` but tombstoned elsewhere does not depend on D.
///
/// Each step seeks the predecessors of one room (`ListPredecessorQuery`, over `room_summary_successor`), so the walk
/// reads the changed rooms and their predecessors only, never a row per stored room (Law 11).
///
/// ```swift
/// for room in try UpgradeLinks.dependents(of: changed, chainLimit: 64, in: txn) { ... }
/// ```
enum UpgradeLinks {
    /// The changed rooms and every room whose successor chain reaches one of them within `chainLimit` links:
    /// a breadth-first walk backwards over the tombstone links, `chainLimit` levels deep, because
    /// `RoomListOrder.isSuperseded` reads the links of at most that many rooms past the room it places.
    static func dependents(of changed: Set<RoomNid>, chainLimit: Int, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Set<RoomNid>
    {
        var rooms = changed
        var frontier = changed.sorted()
        var depth = 0
        while !frontier.isEmpty, depth < chainLimit {
            var next: [RoomNid] = []
            for room in frontier {
                for predecessor in try txn.query(ListPredecessorQuery.ofSuccessor, room) where rooms.insert(predecessor).inserted {
                    next.append(predecessor)
                }
            }
            frontier = next
            depth += 1
        }
        return rooms
    }
}
