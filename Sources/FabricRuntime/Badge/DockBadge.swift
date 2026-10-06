package import FabricSync

/// The one definition of the Dock badge (PN 1.11.2; ES 1.8.10 renders it and states no formula of its own):
/// rooms with notifications or highlights, plus pending invites not from ignored users.
///
/// It counts rooms, not messages, so one busy room cannot dominate it and it agrees with the room list's unread
/// markers; a lower bound counts once it is above zero (`3+` is a room with activity). The UI role computes it
/// from one reader snapshot of every room's counts over all accounts and applies it at most once per second; the
/// headless role never sets a badge (U8).
///
/// The design places this function in FabricNotify; it lives in FabricRuntime with the rest of the delivery-health
/// and attention model of PLAN W9.1, below FabricPresentation, which renders it.
///
/// ```swift
/// let badge = DockBadge.value(rooms)         // .hidden, .count(7) or .overflow
/// ```
package enum DockBadge {
    /// The largest count shown as a number; anything above is shown as "99+".
    package static let largestShownCount = 99

    /// The badge for `rooms`, every room of every account in one snapshot.
    package static func value(_ rooms: [BadgeRoom]) -> BadgeValue {
        let count = rooms.reduce(0) { total, room in total + (room.counts ? 1 : 0) }
        switch count {
        case 0: return .hidden
        case 1...largestShownCount: return .count(count)
        default: return .overflow
        }
    }
}

/// What the Dock shows.
package enum BadgeValue: Sendable, Equatable {
    /// Nothing: no room with activity and no invite.
    case hidden
    /// This number, from 1 to 99.
    case count(Int)
    /// "99+".
    case overflow
}

extension BadgeValue {
    /// The text the Dock tile shows, empty when hidden.
    package var label: String {
        switch self {
        case .hidden: ""
        case .count(let value): String(value)
        case .overflow: "\(DockBadge.largestShownCount)+"
        }
    }
}

/// One room as the badge reads it: its room-total counts or its pending invite.
package enum BadgeRoom: Sendable, Equatable {
    /// A joined room with its room-total notification and highlight counts (DC 11.3).
    case joined(notifications: UnreadCount, highlights: UnreadCount)
    /// A pending invite and whether its inviter is ignored.
    case invited(InviterStanding)
    /// A room the user left, or any other membership: never counted (PN 1.11.1 "Excluded").
    case other
}

extension BadgeRoom {
    /// Whether the room adds one to the badge.
    fileprivate var counts: Bool {
        switch self {
        case .joined(let notifications, let highlights): notifications.value > 0 || highlights.value > 0
        case .invited(.notIgnored): true
        case .invited(.ignored), .other: false
        }
    }
}

/// Whether an invite's sender is on the user's ignore list (invites from ignored users are excluded, U11).
package enum InviterStanding: Sendable, Equatable {
    /// The inviter is not ignored.
    case notIgnored
    /// The inviter is ignored.
    case ignored
}
