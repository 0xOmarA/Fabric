import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The space-child rules no other test can fail on (W3.4, R127): the spec's own five-child ordering example, the
/// tiebreaks of equal orders and equal timestamps, and `m.space.child` events in a room that is not a space, which have
/// no effect (`m.space.child.yaml`: "Has no effect in rooms which are not spaces").
@Suite(.scratchDirectory)
struct SpaceChildOrderSpecTests {
    /// A room of the spec's example.
    static func room(_ letter: String) throws -> RoomId {
        try RoomId("!\(letter):example.org")
    }

    /// `spaces.md`'s worked example: orders " ", "aaaa" and "first" in that order, then the two children without an
    /// order by ascending timestamp: !b, !a, !c, !e, !d.
    @Test func specFiveChildExampleOrders() throws {
        // Arrange
        let children = [
            SpaceChildOrder(order: SpaceOrderString(" "), timestamp: 1_640_341_000_000, room: try Self.room("b")),
            SpaceChildOrder(order: SpaceOrderString("aaaa"), timestamp: 1_640_141_000_000, room: try Self.room("a")),
            SpaceChildOrder(order: SpaceOrderString("first"), timestamp: 1_640_841_000_000, room: try Self.room("c")),
            SpaceChildOrder(order: nil, timestamp: 1_640_641_000_000, room: try Self.room("e")),
            SpaceChildOrder(order: nil, timestamp: 1_640_741_000_000, room: try Self.room("d")),
        ]

        // Act
        let sorted = children.reversed().sorted().map(\.room)

        // Assert
        #expect(sorted == [try Self.room("b"), try Self.room("a"), try Self.room("c"), try Self.room("e"), try Self.room("d")])
    }

    /// Two children of one order fall back to their timestamps, two of one order and one timestamp to their room IDs
    /// ascending whatever the insertion order, and all four rank before every child without an order.
    @Test func equalOrdersFallBackToTimestampThenRoomId() throws {
        // Arrange
        let order = SpaceOrderString("m")
        let later = SpaceChildOrder(order: order, timestamp: 20, room: try Self.room("a"))
        let earlier = SpaceChildOrder(order: order, timestamp: 10, room: try Self.room("z"))
        let tieB = SpaceChildOrder(order: order, timestamp: 30, room: try Self.room("b"))
        let tieA = SpaceChildOrder(order: order, timestamp: 30, room: try Self.room("a2"))
        let unordered = SpaceChildOrder(order: nil, timestamp: 1, room: try Self.room("0"))

        // Act
        let sorted = [unordered, tieB, tieA, later, earlier].sorted().map(\.room)

        // Assert
        #expect(sorted == [try Self.room("z"), try Self.room("a"), try Self.room("a2"), try Self.room("b"), try Self.room("0")])
        #expect(earlier < later)
        #expect(tieA < tieB)
        #expect(!(tieB < tieA))
        #expect(tieB < unordered)
    }

    /// Two children without an order and with one timestamp are ordered by room ID ascending.
    @Test func unorderedEqualTimestampsUseRoomIdAscending() throws {
        // Arrange
        let second = SpaceChildOrder(order: nil, timestamp: 5, room: try Self.room("y"))
        let first = SpaceChildOrder(order: nil, timestamp: 5, room: try Self.room("x"))

        // Act
        let sorted = [second, first].sorted().map(\.room)

        // Assert
        #expect(sorted == [try Self.room("x"), try Self.room("y")])
        #expect(first < second)
        #expect(!(second < first))
    }

    /// A joined room without a type and one of another type carry `m.space.child` events for two joined rooms: neither
    /// lists children or descendants, while a space with the same events lists both.
    @Test func childEventsInANonSpaceRoomHaveNoEffect() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let plain = RoomID.make("plainParent")
        let typed = RoomID.make("typedParent")
        let space = RoomID.make("realSpace")
        let first = RoomID.make("childOne")
        let second = RoomID.make("childTwo")
        try await fixture.join(first, state: try SummaryState.room(first))
        try await fixture.join(second, state: try SummaryState.room(second))
        let edges = { (parent: RoomId) throws -> [Decoded<TimelineEvent>] in
            [
                try SummaryState.event("m.space.child", first.rawValue, #"{"via":["example.org"],"order":"a"}"#, in: parent),
                try SummaryState.event("m.space.child", second.rawValue, #"{"via":["example.org"],"order":"b"}"#, in: parent),
            ]
        }

        // Act
        try await fixture.join(plain, state: try SummaryState.room(plain, extra: try edges(plain)))
        try await fixture.join(typed, state: try SummaryState.room(typed, type: "org.example.board", extra: try edges(typed)))
        try await fixture.join(space, state: try SummaryState.room(space, type: "m.space", extra: try edges(space)))
        let listed = try await fixture.read { snapshot throws(StoreFailure) in
            [
                try SpaceChildren.ordered(of: plain, in: snapshot), try SpaceChildren.ordered(of: typed, in: snapshot),
                try SpaceChildren.ordered(of: space, in: snapshot),
            ]
        }
        let below = try await fixture.read { snapshot throws(StoreFailure) in
            [
                try SpaceChildren.descendants(of: plain, in: snapshot), try SpaceChildren.descendants(of: typed, in: snapshot),
                try SpaceChildren.descendants(of: space, in: snapshot),
            ]
        }

        // Assert
        #expect(listed == [[], [], [first, second]])
        #expect(below == [[], [], [first, second].sorted()])
    }
}
