import FabricRuntime
import FabricSync
import Testing

/// PN-T8 (R2-NOTIFICATIONS-14, U8): the Dock badge follows the one formula of PN 1.11.2 for random room states:
/// rooms with notifications or highlights (a lower bound above zero counts) plus pending invites not from ignored
/// users, shown as the number, "99+" above 99 and hidden at zero. ES's rendering test calls the same function.
struct DockBadgeTests {
    /// Two thousand seeded random states, each with up to 150 rooms of every kind, against the formula written out
    /// independently here; plus the fixed boundaries 0, 1, 99, 100.
    @Test func badgeAndAggregatesFollowFormulas() {
        // Arrange
        var generator = SplitMix64(seed: 0x5EED_BAD6E)
        let states = (0..<2_000).map { _ in RandomRooms.make(using: &generator) } + [[], RandomRooms.counting(1), RandomRooms.counting(99), RandomRooms.counting(100)]

        // Act
        let mismatches = states.filter { rooms in
            let value = DockBadge.value(rooms)
            return value != BadgeOracle.value(rooms) || value.label != BadgeOracle.label(rooms)
        }
        let boundaries = states.suffix(4).map { DockBadge.value($0).label }

        // Assert
        #expect(mismatches.isEmpty)
        #expect(boundaries == ["", "1", "99", "99+"])
    }
}

/// The formula of PN 1.11.2, written out as the specification states it.
private enum BadgeOracle {
    /// The number of rooms the badge counts.
    static func count(_ rooms: [BadgeRoom]) -> Int {
        var count = 0
        for room in rooms {
            switch room {
            case .joined(let notifications, let highlights):
                if amount(notifications) > 0 || amount(highlights) > 0 {
                    count += 1
                }
            case .invited(.notIgnored):
                count += 1
            case .invited(.ignored), .other:
                break
            }
        }
        return count
    }

    /// The expected value.
    static func value(_ rooms: [BadgeRoom]) -> BadgeValue {
        let total = count(rooms)
        if total == 0 {
            return .hidden
        }
        return total > 99 ? .overflow : .count(total)
    }

    /// The expected label.
    static func label(_ rooms: [BadgeRoom]) -> String {
        let total = count(rooms)
        if total == 0 {
            return ""
        }
        return total > 99 ? "99+" : "\(total)"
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

    /// `count` rooms that each count once.
    static func counting(_ count: Int) -> [BadgeRoom] {
        Array(repeating: .joined(notifications: .exact(1), highlights: .exact(0)), count: count)
    }

    /// One random room.
    private static func room(using generator: inout SplitMix64) -> BadgeRoom {
        switch generator.next() % 5 {
        case 0: .invited(generator.next() % 2 == 0 ? .ignored : .notIgnored)
        case 1: .other
        default: .joined(notifications: count(using: &generator), highlights: count(using: &generator))
        }
    }

    /// A random count, exact or a lower bound, often zero.
    private static func count(using generator: inout SplitMix64) -> UnreadCount {
        let value = generator.next() % 3 == 0 ? Int(generator.next() % 40) : 0
        return generator.next() % 2 == 0 ? .exact(value) : .atLeast(value, UnreadUncertainty(causes: [.ownReceiptUnknown]))
    }
}
