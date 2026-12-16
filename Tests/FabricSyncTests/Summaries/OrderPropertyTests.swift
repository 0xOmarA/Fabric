import FabricCore
import FabricStore
import FabricSync
import FabricTestTime
import Foundation
import Testing

/// The two total orders of DC 10.5 and 9.6 as properties over bounded-exhaustive domains. Weaker oracle: the
/// reference order is the tuple order the design states, written in the test; no third-party implementation orders
/// Fabric's sort keys.
///
/// The domains are products of each field's boundary values instead of random samples, so every combination of
/// bounds is covered every run.
struct OrderPropertyTests {
    /// Every combination of section, tag order (absent; -1e300, -1, the double just below -0.5 and -0.5, so that
    /// negatives of different magnitude and a negative pair differing only in the lowest byte must be inverted; -0
    /// and 0, which must tie; 0.5 and the double just above it, a positive pair differing only in the lowest byte;
    /// 1, 4/3 and 1e300), commit (below 0, 0, 1, 2^40 - 1, `Int64.max`) and timestamp (below 0, 0, 3, the largest
    /// kept, `Int64.max`), each in two rooms, 3,000 rooms in all: byte order of the sort keys equals the order section
    /// ascending, rooms with a tag order before rooms without, tag order ascending, activity commit descending,
    /// clamped timestamp descending, room ascending; keys of distinct rooms are distinct and every key is 34 bytes.
    @Test func sortKeyIsTotal() throws {
        // Arrange
        let orders: [TagSortOrder] = [
            .unordered, .ordered(-1e300), .ordered(-1), .ordered((-0.5).nextDown), .ordered(-0.5), .ordered(-0.0), .ordered(0), .ordered(0.5),
            .ordered(0.5.nextUp), .ordered(1), .ordered(4.0 / 3), .ordered(1e300),
        ]
        let commits: [Int64] = [-1, 0, 1, (1 << 40) - 1, .max]
        let timestamps: [Int64] = [-1, 0, 3, ActivityKey.timestampLimit, .max]
        var entries: [SortEntry] = []
        for section in ListSection.allCases {
            for order in orders {
                for commit in commits {
                    for timestamp in timestamps {
                        for _ in 0..<2 {
                            let room = try RoomNid(Int64(entries.count) * 7_919 % 1_000_003 + 1)
                            entries.append(
                                SortEntry(section: section, order: order, activity: ActivityKey(commit: commit, timestamp: timestamp), room: room))
                        }
                    }
                }
            }
        }

        // Act
        let byBytes = entries.sorted { $0.key < $1.key }.map(\.room)
        let byTuple = entries.sorted(by: SortEntry.referenceOrder).map(\.room)
        let distinct = Set(entries.map(\.key)).count

        // Assert
        #expect(entries.count == 3_000)
        #expect(byBytes == byTuple)
        #expect(distinct == entries.count)
        #expect(entries.allSatisfy { $0.key.bytes.count == 34 })
    }

    /// For 3,000 random pairs of rooms of one section that both carry a tag order, the key with the smaller order
    /// sorts first whatever their activity; with equal orders the more recent activity sorts first; a room without
    /// an order sorts after both.
    @Test func orderedKeysCompareByTagOrderInsideTheirSection() throws {
        // Arrange
        var random = SplitMix64(seed: 0x5EED_0A73)
        let pairs = try (0..<3_000).map { index in
            let section = ListSection.allCases[random.below(ListSection.allCases.count)]
            let first = SortEntry(
                section: section, order: .ordered(Double(random.below(5)) / 4),
                activity: ActivityKey(commit: Int64(random.below(1_000)), timestamp: Int64(random.below(10))), room: try RoomNid(Int64(index) * 3 + 1))
            let second = SortEntry(
                section: section, order: .ordered(Double(random.below(5)) / 4),
                activity: ActivityKey(commit: Int64(random.below(1_000)), timestamp: Int64(random.below(10))), room: try RoomNid(Int64(index) * 3 + 2))
            let unordered = SortEntry(section: section, order: .unordered, activity: ActivityKey(commit: 1 << 40, timestamp: 0), room: try RoomNid(Int64(index) * 3 + 3))
            return [first, second, unordered]
        }

        // Act
        let violations = pairs.filter { pair in
            let (first, second, unordered) = (pair[0], pair[1], pair[2])
            guard case .ordered(let a) = first.order, case .ordered(let b) = second.order else {
                return true
            }
            let expectFirst = a != b ? a < b : SortEntry.referenceOrder(first, second)
            return (first.key < second.key) != expectFirst || !(first.key < unordered.key) || !(second.key < unordered.key)
        }

        // Assert
        #expect(violations.isEmpty, "\(violations.prefix(3).map { $0.map(\.order) })")
    }

    /// Every space child over orders of one and two characters from `aAb~ ` (prefixes, ties, both cases, the
    /// smallest and largest printable bytes) or no order, timestamps 0 and 1, and rooms r0 to r2, 186 children in
    /// all, sorts so that every child is before every later one and never after it: the order is irreflexive,
    /// antisymmetric, transitive and total on the domain. Every ordered child comes before every unordered one, and
    /// order strings compare by bytes.
    @Test func spaceOrderIsTotal() {
        // Arrange
        let alphabet = ["a", "A", "b", "~", " "]
        let orders: [SpaceOrderString?] = [nil] + (alphabet + alphabet.flatMap { first in alphabet.map { first + $0 } }).map(SpaceOrderString.init)
        let children = orders.flatMap { order in
            (0..<2).flatMap { timestamp in
                (0..<3).map { room in SpaceChildOrder(order: order, timestamp: Int64(timestamp), room: RoomID.make("r\(room)")) }
            }
        }

        // Act
        let sorted = children.sorted()
        let misordered = sorted.indices.flatMap { earlier in
            sorted.indices.dropFirst(earlier + 1).compactMap { later -> String? in
                sorted[earlier] < sorted[later] && !(sorted[later] < sorted[earlier]) ? nil : "\(sorted[earlier]) / \(sorted[later])"
            }
        }
        let reflexive = children.filter { $0 < $0 }
        let firstUnordered = sorted.firstIndex { $0.order == nil } ?? sorted.count
        let byteOrder = SpaceChildOrder(order: SpaceOrderString("B"), timestamp: 9, room: RoomID.make("z"))
            < SpaceChildOrder(order: SpaceOrderString("a"), timestamp: 1, room: RoomID.make("a"))

        // Assert
        #expect(children.count == 186)
        #expect(Set(children).count == children.count)
        #expect(misordered.isEmpty, "\(misordered.prefix(3))")
        #expect(reflexive.isEmpty)
        #expect(firstUnordered == 180)
        #expect(sorted[firstUnordered...].allSatisfy { $0.order == nil })
        #expect(byteOrder)
        #expect(SpaceOrderString(String(repeating: "x", count: 51)) == nil)
        #expect(SpaceOrderString("caf\u{e9}") == nil)
        #expect(SpaceOrderString("tab\there") == nil)
        #expect(SpaceOrderString("") == nil)
        #expect(SpaceOrderString(" ~") != nil)
    }
}

/// One list entry with its key.
private struct SortEntry {
    /// The section.
    let section: ListSection
    /// The order of the tag that chose the section.
    let order: TagSortOrder
    /// The activity key.
    let activity: ActivityKey
    /// The room.
    let room: RoomNid
    /// The key under test, built once so the sorts compare stored bytes.
    let key: RoomSortKey

    /// An entry with its key.
    init(section: ListSection, order: TagSortOrder, activity: ActivityKey, room: RoomNid) {
        self.section = section
        self.order = order
        self.activity = activity
        self.room = room
        key = RoomSortKey(section: section, position: TagOrderKey(order: order, activity: activity, room: room))
    }

    /// The order DC 10.5 states.
    static func referenceOrder(_ lhs: SortEntry, _ rhs: SortEntry) -> Bool {
        if lhs.section != rhs.section {
            return lhs.section.rawValue < rhs.section.rawValue
        }
        switch (lhs.order, rhs.order) {
        case (.ordered(let left), .ordered(let right)) where left != right: return left < right
        case (.ordered, .unordered): return true
        case (.unordered, .ordered): return false
        case (.ordered, .ordered), (.unordered, .unordered): break
        }
        if lhs.activity.commit != rhs.activity.commit {
            return lhs.activity.commit > rhs.activity.commit
        }
        if lhs.activity.timestamp != rhs.activity.timestamp {
            return lhs.activity.timestamp > rhs.activity.timestamp
        }
        return lhs.room < rhs.room
    }
}
