internal import FabricCore
package import FabricPresentation

/// When the room list may move rows (ES 1.8.4, attacks R1-P16, R2-PERFORMANCE-14).
///
/// While the list or one of its rows holds keyboard focus (reached only by the keyboard: a click never focuses the
/// list) or accessibility focus, moves are frozen: inserts, removals and badge updates apply in place, and moves wait
/// until focus leaves or the user asks for a refresh. While only the pointer is over the list, a pending reorder
/// waits up to 2 s from the moment it became pending and then applies even if the pointer stays. A mouse user who
/// clicks a room and reads it therefore never freezes the list.
///
/// ```swift
/// var policy = RoomListReorderPolicy()
/// policy.pointer = .inside
/// switch policy.decision(pendingSince: arrived, at: now) { case .apply: ...; case .hold(let until): ...; case .freeze: ... }
/// ```
nonisolated package struct RoomListReorderPolicy: Sendable, Equatable {
    /// How long a pending reorder waits for the pointer.
    package static let pointerHold: Duration = .seconds(2)

    /// Whether the pointer is over the list.
    package var pointer = PointerPresence.outside
    /// Whether the list holds keyboard focus.
    package var keyboard = RowFocus.unfocused
    /// Whether a row holds accessibility focus.
    package var accessibility = RowFocus.unfocused

    /// A policy with the pointer outside and no focus.
    package init() {}

    /// What to do with moves that became pending at `pendingSince`, at `now`.
    package func decision(pendingSince: ContinuousClock.Instant, at now: ContinuousClock.Instant) -> ReorderDecision {
        switch (keyboard, accessibility, pointer) {
        case (.focused, _, _), (_, .focused, _):
            return .freeze
        case (.unfocused, .unfocused, .inside):
            let until = pendingSince + Self.pointerHold
            return now >= until ? .apply : .hold(until: until)
        case (.unfocused, .unfocused, .outside):
            return .apply
        }
    }

    /// The order to show while moves wait: the rows shown keep their order (with their new content), rows that are
    /// gone leave, and new rows enter at their place in the new order.
    package static func frozenOrder(shown: [RoomListItem], target: [RoomListItem]) -> [RoomListItem] {
        let byRoom = Dictionary(target.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shownRooms = Set(shown.map(\.id))
        var order = shown.compactMap { byRoom[$0.id] }
        for (index, item) in target.enumerated() where !shownRooms.contains(item.id) {
            order.insert(item, at: min(index, order.count))
        }
        return order
    }
}

/// Whether the pointer is over the list.
nonisolated package enum PointerPresence: Sendable, Equatable {
    /// Over the list.
    case inside
    /// Elsewhere.
    case outside
}

/// What the room list does with pending moves.
nonisolated package enum ReorderDecision: Sendable, Equatable {
    /// Apply them now.
    case apply
    /// Wait until this instant (the pointer is over the list), then apply.
    case hold(until: ContinuousClock.Instant)
    /// Wait until focus leaves the list or the user asks for a refresh.
    case freeze
}
