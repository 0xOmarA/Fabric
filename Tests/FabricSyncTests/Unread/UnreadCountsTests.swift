import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The unread counts projection on scripted histories (DC 11.2 to 11.4): what counts, how the read position
/// moves, uncertainty, threads and the incremental path against a rebuild.
@Suite(.scratchDirectory)
struct UnreadCountsTests {
    /// The room every test uses.
    static let room = try! RoomId("!counts:example.org")

    /// Messages, a mention and a notice from Alice count; reactions and state do not; the mention highlights
    /// and the notice is silent (`.m.rule.suppress_notices`).
    @Test func messagesMentionsAndNoticesCountWhileReactionsAndStateDoNot() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let events: [UnreadEvent] = [
            .message("$m1"), .mention("$m2"), .notice("$m3"), .reaction("$r1", to: try EventId("$m1")), .topic("$t1"),
        ]

        // Act
        try await fixture.sync(Self.room, events, edges: try UnreadEdges.first())
        let counts = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(counts.unread == .exact(3))
        #expect(counts.notify == .exact(2))
        #expect(counts.highlight == .exact(1))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// The account's own message covers everything before it: only Alice's later message counts.
    @Test func ownMessageMovesTheReadPositionPastEarlierEvents() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$a1"), .message("$a2")], edges: try UnreadEdges.first())

        // Act
        try await fixture.sync(
            Self.room, [.message("$own", from: UnreadFixture.me), .message("$a3")], edges: try UnreadEdges.next(since: 2, limit: 20))
        let counts = try await fixture.mainCounts(Self.room)
        let position = try await fixture.position(Self.room, scope: .main)

        // Assert
        #expect(counts.unread == .exact(1))
        #expect(position == .at(EffectiveReadPosition(key: try #require(try await fixture.orderKey(of: "$own")), term: .ownEvent(try await fixture.nid(try EventId("$own"))))))
        #expect(try await fixture.auditMatches(Self.room))
    }
}

/// Sync edges for the tests: the first batch of a room (no `prev_batch`, so a boundary and no gap) and later
/// batches of a continuous stream.
enum UnreadEdges {
    /// The first batch.
    static func first() throws -> SyncTimelineEdges {
        SyncTimelineEdges(limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20), since: nil, epoch: 1)
    }

    /// A later batch from position `since`.
    static func next(since: Int, limit: Int, limited: LimitedFlag = .notLimited, prevBatch: Int? = nil) throws -> SyncTimelineEdges {
        SyncTimelineEdges(
            limited: limited, prevBatch: try prevBatch.map { try PaginationToken("t\($0)") }, requestedLimit: try TimelineLimit(limit),
            since: try SyncToken("t\(since)"), epoch: 1)
    }
}
