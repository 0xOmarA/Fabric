package import FabricSync

/// The one definition of the Dock badge, as Slack's (owner decision, 2026-11-12): a number for what is addressed to
/// the user, a dot for any other unread activity, nothing when everything is read, and the mute settings followed.
///
/// - The number counts unread mentions and keywords (every room's highlight count, a room with alerts hidden included,
///   as a mention in a muted Slack channel still counts), every unread message that notifies in a direct chat whose
///   alerts are shown, and each pending invite not from an ignored user (an invitation asks for the user, as a direct
///   message does). A lower bound counts as its value.
/// - With no number, the dot ("•") shows while a room whose alerts are shown has messages that notify or is marked
///   unread: exactly the rooms the room list draws in bold (`RowNameWeight`).
/// - A room with alerts hidden adds only its mentions; a held room, a knock and a left room add nothing.
///
/// The UI role computes it from one reader snapshot of every room's counts over all accounts and applies it at most
/// once per second; the headless role never sets a badge (U8). It lives in FabricRuntime with the rest of the
/// delivery-health and attention model, below FabricPresentation, which renders it.
///
/// ```swift
/// let badge = DockBadge.value(rooms)         // .hidden, .count(7), .overflow or .activity
/// ```
package enum DockBadge {
    /// The largest count shown as a number; anything above is shown as "99+".
    package static let largestShownCount = 99

    /// The badge for `rooms`, every room of every account in one snapshot.
    package static func value(_ rooms: [BadgeRoom]) -> BadgeValue {
        // Every term and the running sum stop just past what the badge can show, so no count a server sent (stored
        // counts included) can overflow the sum.
        let enough = largestShownCount + 1
        var count = 0
        var activity = false
        for room in rooms {
            count = min(count + min(max(room.addressed, 0), enough), enough)
            activity = activity || room.hasActivity
        }
        switch (count, activity) {
        case (0, false): return .hidden
        case (0, true): return .activity
        case (1...largestShownCount, _): return .count(count)
        default: return .overflow
        }
    }
}

/// What the Dock shows.
package enum BadgeValue: Sendable, Equatable {
    /// Nothing: everything is read.
    case hidden
    /// This number, from 1 to 99, of mentions, direct messages and invites.
    case count(Int)
    /// "99+".
    case overflow
    /// The dot: unread activity, nothing addressed to the user.
    case activity
}

extension BadgeValue {
    /// The dot Slack's badge shows for unread activity.
    package static let activityLabel = "•"

    /// The text the Dock tile shows, empty when hidden.
    package var label: String {
        switch self {
        case .hidden: ""
        case .count(let value): String(value)
        case .overflow: "\(DockBadge.largestShownCount)+"
        case .activity: Self.activityLabel
        }
    }
}

/// One room as the badge reads it.
package enum BadgeRoom: Sendable, Equatable {
    /// A joined room with its room-total counts (DC 11.3) and what decides how they count.
    case joined(JoinedBadgeRoom)
    /// A pending invite and whether its inviter is ignored.
    case invited(InviterStanding)
    /// A room the user left, a knock, a held room, or any other membership: never counted (PN 1.11.1 "Excluded").
    case other
}

/// A joined room's counts and the facts that decide what the badge makes of them.
package struct JoinedBadgeRoom: Sendable, Equatable {
    /// Its unread messages that notify.
    package let notifications: UnreadCount
    /// Its unread mentions and keywords.
    package let highlights: UnreadCount
    /// A direct chat or a group room.
    package let conversation: BadgeConversation
    /// Whether its alerts are shown or hidden (Hide Alerts, the mute override).
    package let alerts: BadgeAlerts
    /// Whether the user marked it unread.
    package let marked: BadgeMark

    /// A room of its parts.
    package init(notifications: UnreadCount, highlights: UnreadCount, conversation: BadgeConversation, alerts: BadgeAlerts, marked: BadgeMark) {
        self.notifications = notifications
        self.highlights = highlights
        self.conversation = conversation
        self.alerts = alerts
        self.marked = marked
    }
}

/// Whether a room is a direct chat for the badge.
package enum BadgeConversation: Sendable, Equatable {
    /// A direct chat (`m.direct`) or the server notices room, as the DMs view lists them.
    case direct
    /// Any other room.
    case group
}

/// Whether a room's alerts are shown.
package enum BadgeAlerts: Sendable, Equatable {
    /// Its messages alert as the account's rules say.
    case shown
    /// Hide Alerts or the mute override: only mentions count.
    case hidden
}

/// Whether the user marked a room unread.
package enum BadgeMark: Sendable, Equatable {
    /// Not marked.
    case notMarked
    /// Marked unread.
    case markedUnread
}

extension BadgeRoom {
    /// What the room adds to the number.
    fileprivate var addressed: Int {
        switch self {
        case .joined(let room):
            switch (room.conversation, room.alerts) {
            case (.direct, .shown): max(room.notifications.value, room.highlights.value)
            case (.group, _), (.direct, .hidden): room.highlights.value
            }
        case .invited(.notIgnored): 1
        case .invited(.ignored), .other: 0
        }
    }

    /// Whether the room has unread activity that shows the dot when nothing adds to the number.
    fileprivate var hasActivity: Bool {
        guard case .joined(let room) = self, room.alerts == .shown else {
            return false
        }
        return room.notifications.value > 0 || room.marked == .markedUnread
    }
}

/// Whether an invite's sender is on the user's ignore list (invites from ignored users are excluded, U11).
package enum InviterStanding: Sendable, Equatable {
    /// The inviter is not ignored.
    case notIgnored
    /// The inviter is ignored.
    case ignored
}
