import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// PN-T16: the join horizon covers post-join events behind a gap (PN 1.7.3, R2-NOTIFICATIONS-01).
@Suite(.scratchDirectory)
struct JoinHorizonTests {
    /// The other member.
    static let alice = try! UserId("@alice:example.org")
    /// The room.
    static let room = try! RoomId("!team:example.org")

    /// The events of one join scenario: pre-join history, the own join transition, post-join events.
    struct Timeline {
        /// Before the join.
        let pre: [TestEvent]
        /// The own join transition event.
        let join: TestEvent
        /// After the join.
        let post: [TestEvent]

        /// A timeline of `pre` and `post` events from Alice around the user's join from an invite.
        init(seed: UInt64, pre: Int, post: Int, previous: String = "invite") {
            self.pre = (0..<pre).map { TestEvent.text("$pre\(seed)_\($0)", from: JoinHorizonTests.alice, "before \($0)") }
            join = TestEvent.member("$join\(seed)", user: LedgerFixture.me, "join", previous: previous)
            self.post = (0..<post).map { TestEvent.text("$post\(seed)_\($0)", from: JoinHorizonTests.alice, "after \($0)") }
        }

        /// Every event, oldest first.
        var all: [TestEvent] {
            pre + [join] + post
        }
    }

    /// Whether every post-join event has exactly one candidate and no pre-join event has any.
    static func check(_ fixture: LedgerFixture, _ timeline: Timeline) async throws -> JoinOutcome {
        let candidates = try await fixture.candidates(room)
        var post = 0
        for event in timeline.post {
            let nid = try await fixture.eventNid(event.id)
            post += candidates.filter { $0.event == nid }.count == 1 ? 1 : 0
        }
        var pre = 0
        for event in timeline.pre {
            let nid = try await fixture.eventNid(event.id)
            pre += candidates.contains { $0.event == nid } ? 1 : 0
        }
        let horizon = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.horizon(of: room, in: snapshot) }
        let work = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }
        return JoinOutcome(postWithOneCandidate: post, preWithCandidate: pre, cause: horizon?.cause, gapWork: work.count)
    }

    /// The join arrives in an incremental segment with pre-join history in the same timeline: the horizon is raised
    /// to the join event, so the pre-join events of the batch are below it.
    @Test(arguments: [UInt64(1), 2, 3])
    func joinInTheTimelineRaisesTheHorizonToTheJoinEvent(seed: UInt64) async throws {
        // Arrange
        var generator = SeededGenerator(seed: seed)
        let timeline = Timeline(seed: seed, pre: Int.random(in: 1...6, using: &generator), post: Int.random(in: 1...6, using: &generator))
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice])
        try await fixture.setMembership(Self.room, .invited, epoch: 2)

        // Act
        try await fixture.sync(Self.room, timeline.all, origin: LedgerOrigins.live()) { txn throws(StoreFailure) in
            try LedgerFixture.membershipWrite(Self.room, .joined, epoch: 3, in: &txn)
        }
        try await fixture.sync(Self.room, [.member("$profile\(seed)", user: LedgerFixture.me, "join", previous: "join", name: "Me")], origin: LedgerOrigins.live())
        let outcome = try await Self.check(fixture, timeline)
        let joinKey = try await fixture.itemKey(timeline.join.id)
        let horizon = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.horizon(of: Self.room, in: snapshot) }

        // Assert
        #expect(outcome.postWithOneCandidate == timeline.post.count)
        #expect(outcome.preWithCandidate == 0)
        #expect(outcome.cause == .joined)
        #expect(horizon?.key == joinKey)
        await fixture.release()
    }

    /// The join is behind a limited segment's gap: everything after the transition's live end is eligible, the gap
    /// gets work, and the gap fill's random pages place post-join events as candidates until the page with the join
    /// raises the horizon and ends the work; pre-join events of that page and later pages never become candidates.
    @Test(arguments: [UInt64(11), 12, 13, 14])
    func joinHorizonCoversPostJoinEventsBehindAGap(seed: UInt64) async throws {
        // Arrange
        var generator = SeededGenerator(seed: seed)
        let timeline = Timeline(seed: seed, pre: Int.random(in: 1...8, using: &generator), post: Int.random(in: 3...12, using: &generator))
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice])
        try await fixture.setMembership(Self.room, .invited, epoch: 2)
        let visible = Array(timeline.post.suffix(2))
        let hidden = timeline.pre + [timeline.join] + timeline.post.dropLast(2)

        // Act
        try await fixture.sync(Self.room, visible, limited: true, origin: LedgerOrigins.live()) { txn throws(StoreFailure) in
            try LedgerFixture.membershipWrite(Self.room, .joined, epoch: 3, in: &txn)
        }
        let workAfterJoin = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }
        let chunks = Array(hidden.randomChunks(using: &generator, maximum: 4).reversed())
        for (index, chunk) in chunks.enumerated() {
            guard let gap = try await fixture.gaps(Self.room).first else {
                break
            }
            let origin = workAfterJoin.isEmpty ? LedgerOrigins.visibleGap(Self.room) : LedgerOrigins.gapFill
            try await fixture.page(Self.room, gap: gap, chunk, closing: index == chunks.count - 1, origin: origin)
        }
        let outcome = try await Self.check(fixture, timeline)

        // Assert
        #expect(workAfterJoin.count == 1)
        #expect(outcome.postWithOneCandidate == timeline.post.count)
        #expect(outcome.preWithCandidate == 0)
        #expect(outcome.cause == .joined)
        #expect(outcome.gapWork == 0)
        await fixture.release()
    }

    /// A join applied locally from an intent's outcome (no timeline), followed by a limited sync whose gap hides the
    /// join event: post-join events are candidates, pre-join ones are not.
    @Test func locallyAppliedJoinThenLimitedSync() async throws {
        // Arrange
        let timeline = Timeline(seed: 21, pre: 3, post: 5)
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice])
        try await fixture.setMembership(Self.room, .invited, epoch: 2)

        // Act
        try await fixture.setMembership(Self.room, .joined, epoch: 3, origin: .intent(.random(), .random()))
        try await fixture.sync(Self.room, Array(timeline.post.suffix(1)), limited: true, origin: LedgerOrigins.live())
        let gap = try #require(try await fixture.gaps(Self.room).first)
        try await fixture.page(Self.room, gap: gap, timeline.pre + [timeline.join] + timeline.post.dropLast(), closing: true, origin: LedgerOrigins.gapFill)
        let outcome = try await Self.check(fixture, timeline)

        // Assert
        #expect(outcome.postWithOneCandidate == timeline.post.count)
        #expect(outcome.preWithCandidate == 0)
        #expect(outcome.gapWork == 0)
        await fixture.release()
    }

    /// A rejoin after old history: the history read before leaving stays below the new horizon, the new join's
    /// events are candidates, and a later own profile change never moves the horizon.
    @Test func rejoinAfterOldHistory() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice])
        try await fixture.sync(Self.room, [.text("$old1", from: Self.alice, "old"), .text("$old2", from: Self.alice, "old")], origin: LedgerOrigins.live())
        try await fixture.setMembership(Self.room, .left, epoch: 1)
        let timeline = Timeline(seed: 31, pre: 0, post: 3, previous: "leave")

        // Act
        try await fixture.sync(Self.room, timeline.all, limited: true, origin: LedgerOrigins.live()) { txn throws(StoreFailure) in
            try LedgerFixture.membershipWrite(Self.room, .joined, epoch: 2, in: &txn)
        }
        let horizonAfterJoin = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.horizon(of: Self.room, in: snapshot) }
        try await fixture.sync(Self.room, [.member("$profile", user: LedgerFixture.me, "join", previous: "join", name: "Me")], origin: LedgerOrigins.live())
        let horizonAfterProfile = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.horizon(of: Self.room, in: snapshot) }
        let outcome = try await Self.check(fixture, timeline)
        let old = try await fixture.candidate(Self.room, try EventId("$old1"))

        // Assert
        #expect(outcome.postWithOneCandidate == 3)
        #expect(old?.state == .withdrawn(.membershipEnded))
        #expect(horizonAfterJoin?.membershipEpoch == 2)
        #expect(horizonAfterProfile == horizonAfterJoin)
        await fixture.release()
    }
}

/// What a join scenario left.
struct JoinOutcome: Equatable {
    /// Post-join events with exactly one candidate.
    let postWithOneCandidate: Int
    /// Pre-join events with a candidate.
    let preWithCandidate: Int
    /// The horizon's cause.
    let cause: HorizonCause?
    /// Gap-work rows left.
    let gapWork: Int
}
