import FabricRuntime
import FabricSync
import FabricTestTime
import Testing

/// The Dock badge follows Slack's (owner decision, 2026-11-12): a number for unread mentions, unread direct messages
/// and invites, a dot for any other unread activity, nothing when everything is read, the mute settings followed. The
/// account menu's badges call the same function.
struct DockBadgeTests {
    /// Two thousand seeded random states, each with up to 150 rooms of every kind, against the rules written out
    /// independently here.
    @Test func badgeFollowsTheRulesForRandomRooms() {
        // Arrange
        var generator = SplitMix64(seed: 0x5EED_BAD6E)
        let states = (0..<2_000).map { _ in RandomRooms.make(using: &generator) }

        // Act
        let mismatches = states.filter { rooms in
            let value = DockBadge.value(rooms)
            return value != BadgeOracle.value(rooms) || value.label != BadgeOracle.label(rooms)
        }

        // Assert
        #expect(mismatches.isEmpty)
    }

    /// One case of each rule, in order: nothing read; group messages show the dot, not their count; a direct chat's
    /// messages and a mention are counted; a muted direct chat and a muted group show nothing, a muted room's mention
    /// still counts; a room marked unread shows the dot, not when muted; an invite counts one, an ignored inviter's
    /// none; a lower bound counts its value; 99 shows as a number and 100 as "99+".
    @Test func eachRuleOnItsOwn() {
        // Arrange
        let cases: [[BadgeRoom]] = [
            [],
            [.joined(Room.group(notifications: 7))],
            [.joined(Room.direct(notifications: 3)), .joined(Room.group(notifications: 7))],
            [.joined(Room.group(notifications: 2, highlights: 1))],
            [.joined(Room.direct(notifications: 3, alerts: .hidden)), .joined(Room.group(notifications: 7, alerts: .hidden))],
            [.joined(Room.group(notifications: 0, highlights: 2, alerts: .hidden))],
            [.joined(Room.group(notifications: 0, marked: .markedUnread))],
            [.joined(Room.group(notifications: 0, marked: .markedUnread, alerts: .hidden))],
            [.invited(.notIgnored), .invited(.ignored), .other],
            [.joined(JoinedBadgeRoom(
                notifications: .atLeast(4, UnreadUncertainty(causes: [.ownReceiptUnknown])), highlights: .exact(0), conversation: .direct,
                alerts: .shown, marked: .notMarked))],
            [.joined(Room.direct(notifications: 99))],
            [.joined(Room.direct(notifications: 99)), .invited(.notIgnored)],
        ]

        // Act
        let labels = cases.map { DockBadge.value($0).label }

        // Assert
        #expect(labels == ["", "•", "3", "1", "", "2", "•", "", "1", "4", "99", "99+"])
    }

    /// A server's count of `Int64.max` (hostile-input audit A10), with an invite or a second such room, shows "99+":
    /// the sum stops past what the badge shows instead of overflowing, which stopped the app at every badge refresh. In
    /// the last case a sum that wrapped instead would land on zero and hide the badge.
    @Test func countsAtTheEndOfTheRangeShowTheOverflowWithoutTrapping() {
        // Arrange
        let cases: [[BadgeRoom]] = [
            [.joined(Room.group(notifications: 0, highlights: .max)), .invited(.notIgnored)],
            [.joined(Room.direct(notifications: .max)), .joined(Room.direct(notifications: .max, highlights: .max))],
            [.invited(.notIgnored), .joined(Room.group(notifications: .max, highlights: .max, alerts: .hidden))],
            [
                .joined(Room.group(notifications: 0, highlights: .max)), .joined(Room.group(notifications: 0, highlights: .max)),
                .invited(.notIgnored), .invited(.notIgnored),
            ],
        ]

        // Act
        let values = cases.map(DockBadge.value)

        // Assert
        #expect(values == [.overflow, .overflow, .overflow, .overflow])
    }
}

/// Rooms of the shapes the cases use.
private enum Room {
    /// A direct chat.
    static func direct(
        notifications: Int, highlights: Int = 0, alerts: BadgeAlerts = .shown, marked: BadgeMark = .notMarked
    ) -> JoinedBadgeRoom {
        JoinedBadgeRoom(
            notifications: .exact(notifications), highlights: .exact(highlights), conversation: .direct, alerts: alerts, marked: marked)
    }

    /// A group room.
    static func group(
        notifications: Int, highlights: Int = 0, marked: BadgeMark = .notMarked, alerts: BadgeAlerts = .shown
    ) -> JoinedBadgeRoom {
        JoinedBadgeRoom(
            notifications: .exact(notifications), highlights: .exact(highlights), conversation: .group, alerts: alerts, marked: marked)
    }
}

/// The badge's rules, written out as the owner's decision states them.
private enum BadgeOracle {
    /// The number: mentions in every room, notifying messages in direct chats whose alerts are shown, one per invite
    /// from someone not ignored.
    static func number(_ rooms: [BadgeRoom]) -> Int {
        var total = 0
        for room in rooms {
            switch room {
            case .joined(let joined):
                let mentions = amount(joined.highlights)
                if joined.conversation == .direct && joined.alerts == .shown {
                    total += max(amount(joined.notifications), mentions)
                } else {
                    total += mentions
                }
            case .invited(.notIgnored):
                total += 1
            case .invited(.ignored), .other:
                break
            }
        }
        return total
    }

    /// Whether any room whose alerts are shown has notifying messages or is marked unread.
    static func activity(_ rooms: [BadgeRoom]) -> Bool {
        rooms.contains { room in
            guard case .joined(let joined) = room, joined.alerts == .shown else {
                return false
            }
            return amount(joined.notifications) > 0 || joined.marked == .markedUnread
        }
    }

    /// The expected value.
    static func value(_ rooms: [BadgeRoom]) -> BadgeValue {
        let total = number(rooms)
        if total > 99 {
            return .overflow
        }
        if total > 0 {
            return .count(total)
        }
        return activity(rooms) ? .activity : .hidden
    }

    /// The expected label.
    static func label(_ rooms: [BadgeRoom]) -> String {
        let total = number(rooms)
        if total > 99 {
            return "99+"
        }
        if total > 0 {
            return "\(total)"
        }
        return activity(rooms) ? "•" : ""
    }

    /// The number a count states, exact or a lower bound.
    private static func amount(_ count: UnreadCount) -> Int {
        switch count {
        case .exact(let value), .atLeast(let value, _): value
        }
    }
}

/// Random room states.
private enum RandomRooms {
    /// A state of up to 150 rooms with random kinds and counts.
    static func make(using generator: inout SplitMix64) -> [BadgeRoom] {
        let size = Int(generator.next() % 151)
        return (0..<size).map { _ in room(using: &generator) }
    }

    /// One random room.
    private static func room(using generator: inout SplitMix64) -> BadgeRoom {
        switch generator.next() % 6 {
        case 0: .invited(generator.next() % 2 == 0 ? .ignored : .notIgnored)
        case 1: .other
        default:
            .joined(
                JoinedBadgeRoom(
                    notifications: count(using: &generator), highlights: count(using: &generator),
                    conversation: generator.next() % 2 == 0 ? .direct : .group, alerts: generator.next() % 3 == 0 ? .hidden : .shown,
                    marked: generator.next() % 4 == 0 ? .markedUnread : .notMarked))
        }
    }

    /// A random count, exact or a lower bound, often zero.
    private static func count(using generator: inout SplitMix64) -> UnreadCount {
        let value = generator.next() % 3 == 0 ? Int(generator.next() % 40) : 0
        return generator.next() % 2 == 0 ? .exact(value) : .atLeast(value, UnreadUncertainty(causes: [.ownReceiptUnknown]))
    }
}
