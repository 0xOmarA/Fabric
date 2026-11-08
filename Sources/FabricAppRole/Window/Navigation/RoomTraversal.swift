package import FabricCore
package import FabricPresentation

/// Go › Previous Room, Next Room, Previous Unread and Next Unread (ES 1.8.8, ⌥↑, ⌥↓, ⌥⇧↑, ⌥⇧↓): the room the window
/// moves to, in the order the room list shows its rooms.
///
/// The steps follow the list as it is drawn, with its filter, so the room reached is always the row above or below
/// where the user looks. From no room, Next starts at the top and Previous at the bottom; a room the list no longer
/// shows (another filter, left meanwhile) counts as no room. The ends do not wrap, so holding the shortcut stops at
/// the last room instead of cycling. An unread room is one whose badge claims something unread: highlights,
/// notifying or quiet messages, or the user's own "marked unread"; a room the counts have not reached yet claims
/// nothing.
///
/// ```swift
/// if case .room(let room) = RoomTraversal.target(from: shown, in: list.traversalItems, step: .next, rooms: .unread) { open(room) }
/// ```
nonisolated package enum RoomTraversal {
    /// The room one `step` from `current` among `items` that `rooms` admits, or none.
    package static func target(from current: RoomId?, in items: [RoomListItem], step: TraversalStep, rooms: TraversalRooms) -> TraversalTarget {
        let start = current.flatMap { room in items.firstIndex { $0.id == room } }
        let candidates: [Int] =
            switch (step, start) {
            case (.next, .some(let index)): Array(items.indices.dropFirst(index + 1))
            case (.next, .none): Array(items.indices)
            case (.previous, .some(let index)): Array(items.indices.prefix(index).reversed())
            case (.previous, .none): Array(items.indices.reversed())
            }
        guard let found = candidates.first(where: { rooms.admits(items[$0]) }) else {
            return .none
        }
        return .room(items[found].id)
    }
}

/// A direction of the room steps.
nonisolated package enum TraversalStep: Sendable, Equatable {
    /// Up the list.
    case previous
    /// Down the list.
    case next
}

/// Which rooms a step may land on.
nonisolated package enum TraversalRooms: Sendable, Equatable {
    /// Any room.
    case any
    /// Rooms with something unread.
    case unread

    /// Whether `item` is one of these rooms.
    func admits(_ item: RoomListItem) -> Bool {
        switch self {
        case .any:
            return true
        case .unread:
            switch item.badge {
            case .highlight, .notify, .quiet, .markedUnread: return true
            case .none, .notCounted: return false
            }
        }
    }
}

/// Where a step lands.
nonisolated package enum TraversalTarget: Sendable, Equatable {
    /// This room.
    case room(RoomId)
    /// Nowhere: no such room lies that way.
    case none
}
