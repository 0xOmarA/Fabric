import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// The summary side of a catch-up segment as counted work (C20, R1-P3, DC 4.1 and 10.3; docs/TESTING.md rule 4): one
/// sync commit placing messages in many rooms, each room in its savepoint with the relations index, the summary, the
/// room-list order and the space graph run there, as the room ingest applies a segment.
///
/// Two counts of the commit body are compared at two segment sizes. `projectionSteps` (the SQLite steps of the
/// projections) grows with the rooms or parts and no faster, so no projection reads beyond the room it runs for.
/// `bookkeepingVisits` (the dirty set, projection backlog and savepoint journal) grows the same way, so a room's run,
/// or the run of the next part of an oversized room, handles that room's new marks only. The bookkeeping before
/// commit f7e97de2, where each part's run compared the room's earlier marks with those each projection had consumed,
/// makes the parts case quadratic and fails it.
///
/// The steps may exceed the linear bound by one per room or part of the larger segment (`tolerance`: 60 rooms, 100
/// parts): the tables' B-trees gain a level as the store grows, which costs a step here and there and never one per
/// row already stored. The visits are compared without tolerance.
@Suite(.scratchDirectory)
struct SummarySegmentWorkTests {
    /// Messages each room receives in the measured segment: more than one, so the preview is the newest of several.
    static let messagesPerRoom = 4

    /// Segments of 6 and 60 joined rooms, 4 messages each, cost projection steps and bookkeeping visits at most
    /// linear in the rooms, and after the larger one the last and the first room each preview their newest message.
    @Test func roomsOfASegmentCostWorkLinearInTheRooms() async throws {
        // Arrange
        let fixtures = [6: try await Self.joined(rooms: 6), 60: try await Self.joined(rooms: 60)]
        var costs: [Int: SegmentCost] = [:]

        // Act
        let steps = try await WorkScaling.expectAtMostLinear(sizes: [6, 60], tolerance: 60) { rooms in
            let fixture = try #require(fixtures[rooms])
            let cost = try await fixture.deliverIsolated(segment: Self.segment(Self.rooms(rooms)))
            costs[rooms] = cost
            return cost.projectionSteps
        }
        let visits = try await WorkScaling.expectAtMostLinear(sizes: [6, 60], tolerance: 0) { rooms in
            try #require(costs[rooms]).bookkeepingVisits
        }
        let large = try #require(fixtures[60])
        let last = try await large.summary(Self.rooms(60)[59])
        let first = try await large.summary(Self.rooms(60)[0])

        // Assert
        #expect(steps.violations == [], "\(steps.samples)")
        #expect(visits.violations == [], "\(visits.samples)")
        #expect(last?.preview == .text(UserText("catch-up \(Self.messagesPerRoom - 1)")))
        #expect(first?.preview == .text(UserText("catch-up \(Self.messagesPerRoom - 1)")))
    }

    /// One joined room receiving 10 and 100 parts of two messages in one commit, each part in its own savepoint with
    /// its projections run there, costs projection steps and bookkeeping visits at most linear in the parts, and the
    /// room previews the newest message of its last part.
    @Test func partsOfOneRoomCostWorkLinearInTheParts() async throws {
        // Arrange
        let fixtures = [10: try await Self.joined(rooms: 1), 100: try await Self.joined(rooms: 1)]
        let room = Self.rooms(1)[0]
        var costs: [Int: SegmentCost] = [:]

        // Act
        let steps = try await WorkScaling.expectAtMostLinear(sizes: [10, 100], tolerance: 100) { parts in
            let fixture = try #require(fixtures[parts])
            let cost = try await fixture.deliverIsolated(segment: Self.parts(parts, of: room))
            costs[parts] = cost
            return cost.projectionSteps
        }
        let visits = try await WorkScaling.expectAtMostLinear(sizes: [10, 100], tolerance: 0) { parts in
            try #require(costs[parts]).bookkeepingVisits
        }
        let large = try #require(fixtures[100])
        let summary = try await large.summary(room)

        // Assert
        #expect(steps.violations == [], "\(steps.samples)")
        #expect(visits.violations == [], "\(visits.samples)")
        #expect(summary?.preview == .text(UserText("part 99 message 1")))
    }

    /// The rooms of a segment of `count` rooms.
    static func rooms(_ count: Int) -> [RoomId] {
        (0..<count).map { RoomID.make("work\($0)") }
    }

    /// A store with `rooms` rooms joined in one commit, each showing a first message.
    static func joined(rooms count: Int) async throws -> SummaryFixture {
        let fixture = try await SummaryFixture.make()
        let ids = rooms(count)
        try await fixture.join(try ids.map { RoomJoin(room: $0, state: try SummaryState.room($0)) })
        try await fixture.deliver(segment: ids.enumerated().map { SegmentRoom(room: $1, events: [.message("s\($0)", "latest")]) })
        return fixture
    }

    /// The measured segment: `messagesPerRoom` messages in each of `ids`, newest last.
    static func segment(_ ids: [RoomId]) -> [SegmentRoom] {
        ids.enumerated().map { index, room in
            SegmentRoom(
                room: room,
                events: (0..<messagesPerRoom).map { .message("m\($0)r\(index)", "catch-up \($0)", timestamp: 3_000 + Int64($0)) })
        }
    }

    /// `count` parts of two messages each for `room`, newest last.
    static func parts(_ count: Int, of room: RoomId) -> [SegmentRoom] {
        (0..<count).map { part in
            SegmentRoom(
                room: room,
                events: (0..<2).map { .message("p\(part)m\($0)", "part \(part) message \($0)", timestamp: 3_000 + Int64(part * 2 + $0)) })
        }
    }
}
