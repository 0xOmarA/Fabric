package import FabricCore
internal import FabricPresentation
package import FabricUI

/// Go › Previous Room, Next Room, Previous Unread and Next Unread (ES 1.8.8, ⌥↑, ⌥↓, ⌥⇧↑, ⌥⇧↓): the row the window
/// moves to, in the order the room list draws its rows.
///
/// The steps follow the list as it is drawn, with its filter and collapsed sections, so the room reached is always the
/// row above or below where the user looks. A room listed in two sections is a row in each: a step leaves from the
/// row selected and names the row it reached, so the list selects that copy and the next step goes on from there.
/// From no row, Next starts at the top and Previous at the bottom; a shown room the list no longer draws (another
/// filter, left meanwhile) counts as no row. The ends do not wrap, so holding the shortcut stops at the last room
/// instead of cycling. An unread room is one whose badge claims something unread: highlights, notifying or quiet
/// messages, or the user's own "marked unread"; a room the counts have not reached yet claims nothing.
///
/// ```swift
/// let current = shown.flatMap(list.rowID(of:))
/// if case .room(let room, let section) = RoomTraversal.target(from: current, in: list.rows, step: .next, rooms: .unread) {
///     list.select(room, in: section)
///     open(room)
/// }
/// ```
nonisolated package enum RoomTraversal {
    /// The conversation row one `step` from the row `current` among `rows` that `rooms` admits, or none.
    package static func target(from current: SidebarRowID?, in rows: [SidebarRow], step: TraversalStep, rooms: TraversalRooms) -> TraversalTarget {
        let start = current.flatMap { id in rows.firstIndex { $0.id == id } }
        let candidates: [Int] =
            switch (step, start) {
            case (.next, .some(let index)): Array(rows.indices.dropFirst(index + 1))
            case (.next, .none): Array(rows.indices)
            case (.previous, .some(let index)): Array(rows.indices.prefix(index).reversed())
            case (.previous, .none): Array(rows.indices.reversed())
            }
        for index in candidates {
            if case .room(let item, let section) = rows[index], rooms.admits(item) {
                return .room(item.id, section)
            }
        }
        return .none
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
    /// This room's row in this section.
    case room(RoomId, SidebarSectionID)
    /// Nowhere: no such room lies that way.
    case none
}
