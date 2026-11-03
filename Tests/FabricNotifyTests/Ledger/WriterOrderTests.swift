import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// PN-S45 and PN-S46's writer races as fixed orders (PN 1.7.3, C1; attacks R1-IC-01, R1-B14; R3-INTEGRITY-01,
/// R3-INTEGRITY-03, R3-INTEGRITY-04): every pair of writers that can place the same mention is applied in each order
/// in turn, so no order is left to a scheduler, and the mention is notified exactly once whichever writer placed it.
/// `HorizonEligibilityTests` draws the same writers in random interleavings; these cases name the orders the system
/// tests used to race.
@Suite(.scratchDirectory)
struct WriterOrderTests {
    /// The sender of every message.
    static let alice = try! UserId("@alice:example.org")
    /// The third member, so the room is not a two-member room.
    static let bob = try! UserId("@bob:example.org")
    /// The room.
    static let room = try! RoomId("!race:example.org")

    /// A message from Alice mentioning the user.
    static func mention(_ id: String) -> TestEvent {
        .text(id, from: alice, "hey \(id)", mentions: [LedgerFixture.me])
    }

    /// A plain message from Alice.
    static func message(_ id: String) -> TestEvent {
        .text(id, from: alice, "msg \(id)")
    }

    /// Who places the page that ends a gap's hidden events, and who the page before it.
    enum PageWriters: CaseIterable, Sendable {
        /// The notification gap fill pages first, then a visible-gap page closes the gap.
        case fillThenVisible
        /// A visible-gap page first, then the gap fill closes the gap.
        case visibleThenFill

        /// The origins of the first and the closing page.
        var origins: [CommitOrigin] {
            switch self {
            case .fillThenVisible: [LedgerOrigins.gapFill, LedgerOrigins.visibleGap(WriterOrderTests.room)]
            case .visibleThenFill: [LedgerOrigins.visibleGap(WriterOrderTests.room), LedgerOrigins.gapFill]
            }
        }
    }

    /// PN-S46's first quarantine run: a live delta carrying a mention is quarantined, which raises one
    /// `quarantinedActivity` alert; the gap fill's intent is queued; a later limited batch's live-end gap coalesces
    /// with the quarantine gap; two pages, by the gap fill and by a visible-gap pagination in either order, place the
    /// hidden messages and close the gap. The mention has one candidate and one presented row, shown individually; the
    /// gap's work follows the surviving gap and ends with the closing page; the repair withdraws the alert.
    @Test(arguments: PageWriters.allCases)
    func quarantinedMentionIsNotifiedOnceWhicheverPageWriterPlacesIt(_ writers: PageWriters) async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice, Self.bob])
        try await fixture.sync(Self.room, [Self.message("$before")], origin: LedgerOrigins.live(since: "s0"))
        try await fixture.quarantineDelta(Self.room, since: "s1", nextBatch: "q1", origin: LedgerOrigins.live(since: "s1"))
        try await fixture.runWorkJob()
        let quarantinedView = try await fixture.inspect(Self.room, events: [])
        try await fixture.sync(Self.room, [Self.message("$after")], limited: true, origin: LedgerOrigins.live(since: "q1"))
        let coalesced = try await fixture.inspect(Self.room, events: [])
        let gap = try #require(coalesced.gaps[Self.room]?.last)

        // Act
        try await fixture.page(Self.room, gap: gap, [Self.message("$hidden")], closing: false, origin: writers.origins[0])
        try await fixture.page(Self.room, gap: gap, [Self.mention("$mention")], closing: true, origin: writers.origins[1])
        let placed = try await fixture.inspect(Self.room, events: [try EventId("$mention"), try EventId("$hidden")])
        try await fixture.repair(Self.room)
        let repaired = try await fixture.inspect(Self.room, events: [])

        // Assert
        #expect(quarantinedView.liveAlerts.count == 1)
        #expect(quarantinedView.gapWork(of: Self.room).count == 1)
        #expect(coalesced.gaps[Self.room]?.count == quarantinedView.gaps[Self.room]?.count)
        #expect(coalesced.gapWork(of: Self.room).map(\.intent) == quarantinedView.gapWork(of: Self.room).map(\.intent))
        #expect(coalesced.gapWork(of: Self.room).map(\.gap) == [gap])
        #expect(placed.candidateCount(Self.room, try EventId("$mention")) == 1)
        #expect(placed.candidate(Self.room, try EventId("$mention"))?.state == .shown(.individual))
        #expect(placed.presented(of: try EventId("$mention")).count == 1)
        #expect(placed.candidateCount(Self.room, try EventId("$hidden")) == 1)
        #expect(placed.gapWork(of: Self.room).isEmpty)
        #expect(placed.liveAlerts.count == 1)
        #expect(repaired.liveAlerts.isEmpty)
        #expect(repaired.quarantineAlerts[Self.room]?.state == .withdrawn)
        await fixture.release()
    }

    /// PN-S46's second quarantine run: the room gets no further batch, so the quarantine gap's fill runs before any
    /// later sync of the room; it places the quarantined mention, which is notified once.
    @Test func quarantinedMentionIsNotifiedOnceByAFillBeforeAnyLaterBatch() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice, Self.bob])
        try await fixture.sync(Self.room, [Self.message("$before")], origin: LedgerOrigins.live(since: "s0"))
        try await fixture.quarantineDelta(Self.room, since: "s1", nextBatch: "q1", origin: LedgerOrigins.live(since: "s1"))
        try await fixture.runWorkJob()
        let gap = try #require(try await fixture.gaps(Self.room).last)

        // Act
        try await fixture.page(Self.room, gap: gap, [Self.mention("$mention")], closing: true, origin: LedgerOrigins.gapFill)
        let placed = try await fixture.inspect(Self.room, events: [try EventId("$mention")])

        // Assert
        #expect(placed.candidateCount(Self.room, try EventId("$mention")) == 1)
        #expect(placed.candidate(Self.room, try EventId("$mention"))?.state == .shown(.individual))
        #expect(placed.presented(of: try EventId("$mention")).count == 1)
        #expect(placed.gaps[Self.room]?.contains(gap) == false)
        #expect(placed.gapWork(of: Self.room).isEmpty)
        #expect(placed.liveAlerts.count == 1)
        await fixture.release()
    }

    /// PN-S46's third quarantine run: the quarantined delta of 15 mentions carries the user's `m.read` (from the
    /// second session) at the 12th; when the gap fill places them before the repair, the read resolves in the same
    /// transaction, so none of the 12 is notified and only the 13th to the 15th are.
    @Test func readReceiptInAQuarantinedDeltaSuppressesTheMessagesItCovers() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice, Self.bob])
        try await fixture.sync(Self.room, [Self.message("$before")], origin: LedgerOrigins.live(since: "s0"))
        let delta = (1...15).map { Self.mention("$m\($0)") }
        try await fixture.quarantineDelta(Self.room, since: "s1", nextBatch: "q1", readUpTo: try EventId("$m12"), origin: LedgerOrigins.live(since: "s1"))
        let gap = try #require(try await fixture.gaps(Self.room).last)

        // Act
        try await fixture.page(Self.room, gap: gap, delta, closing: true, origin: LedgerOrigins.gapFill)
        let placed = try await fixture.inspect(Self.room, events: delta.map(\.id))

        // Assert
        let read = delta.prefix(12).map(\.id)
        let unread = delta.suffix(3).map(\.id)
        #expect(read.map { placed.candidate(Self.room, $0)?.state } == Array(repeating: .suppressed(.readBeforeShown), count: 12))
        #expect(read.allSatisfy { placed.presented(of: $0).isEmpty })
        #expect(unread.map { placed.candidate(Self.room, $0)?.state } == Array(repeating: .shown(.individual), count: 3))
        #expect(unread.map { placed.presented(of: $0).count } == [1, 1, 1])
        await fixture.release()
    }

    /// The writers of PN-S46's first race: a repair's rebuild of the room's projections (DC 6.9 `rebuild`), a
    /// visible-gap page placing the two older mentions a limited batch hid, and a live segment of three new ones.
    enum RaceWriter: Sendable, CustomStringConvertible {
        /// The repair's rebuild.
        case repair
        /// The visible-gap page.
        case visibleGap
        /// The live segment.
        case live

        /// The name a case shows.
        var description: String {
            switch self {
            case .repair: "repair"
            case .visibleGap: "visibleGap"
            case .live: "live"
            }
        }
    }

    /// Every order of the three writers.
    static let raceOrders: [[RaceWriter]] = [
        [.repair, .visibleGap, .live], [.repair, .live, .visibleGap], [.visibleGap, .repair, .live],
        [.visibleGap, .live, .repair], [.live, .repair, .visibleGap], [.live, .visibleGap, .repair],
    ]

    /// PN-S46's first race in each of the six orders of its writers: the five mentions have five candidates and five
    /// presented rows, one each, all shown individually, and the audit of the room finds the ledger agreeing with a
    /// rebuild.
    @Test(arguments: raceOrders)
    func mentionsPlacedByARepairAVisibleGapPageAndALiveSegmentInAnyOrderAreNotifiedOnce(_ order: [RaceWriter]) async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice, Self.bob])
        try await fixture.sync(Self.room, [Self.message("$before")], origin: LedgerOrigins.live(since: "s0"))
        try await fixture.sync(Self.room, [Self.message("$edge")], limited: true, origin: LedgerOrigins.live(since: "s1"))
        let gap = try #require(try await fixture.gaps(Self.room).last)
        let older = [Self.mention("$m1"), Self.mention("$m2")]
        let newer = [Self.mention("$m3"), Self.mention("$m4"), Self.mention("$m5")]

        // Act
        for writer in order {
            switch writer {
            case .repair: try await Self.rebuildRoom(fixture)
            case .visibleGap: try await fixture.page(Self.room, gap: gap, older, closing: true, origin: LedgerOrigins.visibleGap(Self.room))
            case .live: try await fixture.sync(Self.room, newer, origin: LedgerOrigins.live(since: "s2"))
            }
        }
        let placed = try await fixture.inspect(Self.room, events: (older + newer).map(\.id))
        let mismatches = try await ProjectionAudit(registry: try ProjectionRegistry(fixture.projections), readers: fixture.readers).audit([.room(Self.room)]).mismatches

        // Assert
        let mentions = (older + newer).map(\.id)
        #expect(mentions.map { placed.candidateCount(Self.room, $0) } == [1, 1, 1, 1, 1])
        #expect(mentions.map { placed.presented(of: $0).count } == [1, 1, 1, 1, 1])
        #expect(mentions.allSatisfy { placed.candidate(Self.room, $0)?.state == .shown(.individual) })
        #expect(mismatches.isEmpty)
        await fixture.release()
    }

    /// Rebuilds every projection of the room in one transaction, as the repair's `rebuild` step does for a room of
    /// fewer keys than one chunk.
    static func rebuildRoom(_ fixture: LedgerFixture) async throws {
        let projections = fixture.projections
        try await fixture.write(.intent(.random(), .random())) { txn throws(StoreFailure) in
            for projection in projections {
                try projection.rebuild(.room(room), in: &txn)
            }
        }
    }

    /// The order of PN-S45's writers in a room: the room's bootstrap chunk (DC's history job paging into the gap the
    /// skeleton left) and the live segment carrying the mention.
    enum BootstrapRace: CaseIterable, Sendable {
        /// The chunk is applied first, then the live segment.
        case chunkThenLive
        /// The live segment is applied first (the chunk's response was delayed until the mention was stored).
        case liveThenChunk
        /// A limited live segment first, whose gap hides a message, then a chunk that pages into that gap and overlaps
        /// the mention the segment placed.
        case chunkOverlapsLimitedLive
    }

    /// PN-S45: during a fresh login of three rooms, each room's bootstrap chunk and the live stream place events in
    /// each order: every mention has exactly one candidate and one presented row, shown individually with its sound;
    /// the history the chunks place below the horizon has no candidate; and a message the chunk places after the
    /// horizon has exactly one.
    @Test(arguments: BootstrapRace.allCases)
    func mentionRacingABootstrapChunkIsNotifiedOnce(_ race: BootstrapRace) async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let rooms = try (0..<3).map { try RoomId("!boot\($0):example.org") }
        try await fixture.createRooms(rooms, members: [Self.alice, Self.bob], origin: LedgerOrigins.initialSkeleton(.partial(index: 0)))
        for (index, room) in rooms.enumerated() {
            let segment: BatchSegment = index == rooms.count - 1 ? .final(index: index + 1) : .partial(index: index + 1)
            try await fixture.sync(room, [Self.message("$skeleton\(index)")], limited: true, origin: LedgerOrigins.initialSkeleton(segment))
        }
        let mentions = (0..<3).map { Self.mention("$boot\($0)") }
        let history = (0..<3).map { Self.message("$history\($0)") }
        let hidden = (0..<3).map { Self.message("$hidden\($0)") }

        // Act
        for (index, room) in rooms.enumerated() {
            let skeletonGap = try #require(try await fixture.gaps(room).first)
            let chunk = CommitOrigin.job(JobName("bootstrap"), .random())
            switch race {
            case .chunkThenLive:
                try await fixture.page(room, gap: skeletonGap, [history[index]], closing: true, origin: chunk)
                try await fixture.sync(room, [mentions[index]], origin: LedgerOrigins.live(since: "l\(index)"))
            case .liveThenChunk:
                try await fixture.sync(room, [mentions[index]], origin: LedgerOrigins.live(since: "l\(index)"))
                try await fixture.page(room, gap: skeletonGap, [history[index]], closing: true, origin: chunk)
            case .chunkOverlapsLimitedLive:
                try await fixture.sync(room, [mentions[index]], limited: true, origin: LedgerOrigins.live(since: "l\(index)"))
                let liveGap = try #require(try await fixture.gaps(room).last)
                try await fixture.page(room, gap: liveGap, [hidden[index], mentions[index]], closing: true, origin: chunk)
            }
        }
        let placed = try await fixture.inspect(rooms, events: (mentions + history + hidden).map(\.id))

        // Assert
        #expect(zip(rooms, mentions).map { placed.candidateCount($0, $1.id) } == [1, 1, 1])
        #expect(mentions.map { placed.presented(of: $0.id).count } == [1, 1, 1])
        #expect(zip(rooms, mentions).allSatisfy { placed.candidate($0, $1.id)?.state == .shown(.individual) })
        #expect(mentions.map { placed.presented(of: $0.id).first?.request?.sound } == Array(repeating: .standard, count: 3))
        #expect(zip(rooms, history).map { placed.candidateCount($0, $1.id) } == [0, 0, 0])
        let expectedHidden = race == .chunkOverlapsLimitedLive ? [1, 1, 1] : [0, 0, 0]
        #expect(zip(rooms, hidden).map { placed.candidateCount($0, $1.id) } == expectedHidden)
        await fixture.release()
    }
}
