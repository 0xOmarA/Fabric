import FabricCore
import FabricStore
import FabricSync
import Foundation
import Testing

/// The two total orders of DC 10.5 and 9.6 as properties over random inputs. Weaker oracle: the reference
/// order is the tuple order the design states, written in the test; no third-party implementation orders
/// Fabric's sort keys.
struct OrderPropertyTests {
    /// For 10,000 random rooms (every section; tag orders absent, equal, 0, 1, -0, negative, above 1 and huge;
    /// commits and timestamps at and beyond their bounds), byte order of the sort keys equals the order section
    /// ascending, rooms with a tag order before rooms without, tag order ascending, activity commit descending,
    /// clamped timestamp descending, room ascending; and keys of distinct rooms are distinct.
    @Test func sortKeyIsTotal() throws {
        // Arrange
        var random = SeededRandom(seed: 0x5EED_0105)
        let entries = try (1...10_000).map { index in
            SortEntry(
                section: ListSection.allCases[random.below(ListSection.allCases.count)], order: Self.order(&random),
                activity: ActivityKey(commit: Self.extreme(&random, below: 1 << 40), timestamp: Self.extreme(&random, below: 1 << 50)),
                room: try RoomNid(Int64(index) * 7_919 % 1_000_003 + 1))
        }

        // Act
        let byBytes = entries.sorted { $0.key < $1.key }.map(\.room)
        let byTuple = entries.sorted(by: SortEntry.referenceOrder).map(\.room)
        let distinct = Set(entries.map(\.key)).count

        // Assert
        #expect(byBytes == byTuple)
        #expect(distinct == entries.count)
        #expect(entries.allSatisfy { $0.key.bytes.count == 34 })
    }

    /// For 3,000 random pairs of rooms of one section that both carry a tag order, the key with the smaller order
    /// sorts first whatever their activity; with equal orders the more recent activity sorts first; a room without
    /// an order sorts after both.
    @Test func orderedKeysCompareByTagOrderInsideTheirSection() throws {
        // Arrange
        var random = SeededRandom(seed: 0x5EED_0A73)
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

    /// For 10,000 random triples of space children (valid and absent orders sharing prefixes, equal
    /// timestamps, shared rooms), the order is irreflexive, antisymmetric, transitive and total, puts every
    /// ordered child before every unordered one, and compares order strings by bytes.
    @Test func spaceOrderIsTotal() {
        // Arrange
        var random = SeededRandom(seed: 0x5EED_0906)
        let triples = (0..<10_000).map { _ in
            [Self.child(&random), Self.child(&random), Self.child(&random)]
        }

        // Act
        let violations = triples.filter { triple in !Self.isTotal(triple[0], triple[1], triple[2]) }
        let orderedFirst = triples.flatMap { $0 }.filter { $0.order != nil }.allSatisfy { ordered in
            triples.prefix(50).flatMap { $0 }.filter { $0.order == nil }.allSatisfy { ordered < $0 }
        }
        let byteOrder = SpaceChildOrder(order: SpaceOrderString("B"), timestamp: 9, room: RoomID.make("z"))
            < SpaceChildOrder(order: SpaceOrderString("a"), timestamp: 1, room: RoomID.make("a"))

        // Assert
        #expect(violations.isEmpty, "\(violations.prefix(3))")
        #expect(orderedFirst)
        #expect(byteOrder)
        #expect(SpaceOrderString(String(repeating: "x", count: 51)) == nil)
        #expect(SpaceOrderString("caf\u{e9}") == nil)
        #expect(SpaceOrderString("tab\there") == nil)
        #expect(SpaceOrderString("") == nil)
        #expect(SpaceOrderString(" ~") != nil)
    }

    /// A tag order biased toward the cases the key must order: none, a few shared values (ties), the bounds 0 and 1,
    /// -0, negatives, values above 1, a huge value, and random values in between.
    private static func order(_ random: inout SeededRandom) -> TagSortOrder {
        switch random.below(10) {
        case 0, 1: .unordered
        case 2: .ordered(0)
        case 3: .ordered(1)
        case 4: .ordered(-0.0)
        case 5: .ordered([0.25, 0.5, 0.75][random.below(3)])
        case 6: .ordered(-Double(random.below(1_000)) / 7)
        case 7: .ordered(1 + Double(random.below(1_000)) / 3)
        case 8: .ordered(random.chance(50) ? 1e300 : -1e300)
        default: .ordered(Double(random.next() % 1_000_000) / 1_000_000)
        }
    }

    /// A value biased toward the bounds: 0, the largest valid value, negatives and values beyond it.
    private static func extreme(_ random: inout SeededRandom, below bound: Int64) -> Int64 {
        switch random.below(6) {
        case 0: 0
        case 1: -Int64(random.below(1_000))
        case 2: Int64.max - Int64(random.below(10))
        case 3: Int64(random.below(4))
        default: Int64(random.next() % UInt64(bound))
        }
    }

    /// A random child: orders from a small alphabet (prefixes and ties), timestamps from a small range, rooms
    /// from a small set.
    private static func child(_ random: inout SeededRandom) -> SpaceChildOrder {
        let alphabet = Array("aAb~ ")
        let order = random.chance(60)
            ? SpaceOrderString(String((0..<(1 + random.below(3))).map { _ in alphabet[random.below(alphabet.count)] })) : nil
        return SpaceChildOrder(order: order, timestamp: Int64(random.below(3)), room: RoomID.make("r\(random.below(4))"))
    }

    /// Whether `<` is irreflexive, antisymmetric, transitive and total on the three values.
    private static func isTotal(_ a: SpaceChildOrder, _ b: SpaceChildOrder, _ c: SpaceChildOrder) -> Bool {
        let pairs = [(a, b), (b, c), (a, c), (b, a), (c, b), (c, a)]
        let irreflexive = !(a < a) && !(b < b) && !(c < c)
        let antisymmetric = pairs.allSatisfy { !($0 < $1 && $1 < $0) }
        let total = pairs.allSatisfy { $0 < $1 || $1 < $0 || $0 == $1 }
        let transitive = [(a, b, c), (a, c, b), (b, a, c), (b, c, a), (c, a, b), (c, b, a)].allSatisfy { x, y, z in
            !(x < y && y < z) || x < z
        }
        return irreflexive && antisymmetric && total && transitive
    }
}

/// One random list entry with its key.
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
