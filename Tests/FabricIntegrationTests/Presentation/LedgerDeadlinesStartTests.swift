import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// When the ledger's deadline timer starts watching for the lease's first final segment (PN 1.3.5, PN 1.9 "Owner
/// change"): from when it is built with the owner, before the lease starts its sync loop, and not from when its own
/// loop first runs. The lease's first `/sync` asks the server not to wait, so its final segment can commit before the
/// timer's task has run. The production `LedgerDeadlines` runs on `RingRig`'s fixture and manual clock.
@Suite(.scratchDirectory, .scenarioAudit)
struct LedgerDeadlinesStartTests {
    /// Bob's 30 s call invite arrives in the lease's first final segment, which commits after the timer was built and
    /// before its loop ran. The ring still keeps its deadlines: it re-alerts once, after 25 s of awake time, and at its
    /// end (29 s after the invite reached the homeserver) it ends as `expired` and is withdrawn. A timer that started
    /// watching inside its loop would miss that segment and keep the ring's end and re-alerts unscheduled until the next
    /// final segment, up to one long poll later.
    @Test
    func aRingInTheFirstSegmentCommittedBeforeTheTimerRanStillReAlertsAndEndsOnTime() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        fixture.homeserver.set(RingMatrixTests.start)
        try await fixture.createRoom(RingMatrixTests.room, members: [RingMatrixTests.bob])
        let deadlines = LedgerDeadlines(
            ledger: fixture.ledger, writer: fixture.writer, readers: fixture.readers, feed: fixture.feed, homeserver: fixture.homeserver,
            time: fixture.time.timeSource)
        var invite = PosterEvent.invite("$call", from: RingMatrixTests.bob, call: "c1", lifetime: 30_000)
        invite.age = 1_000
        try await fixture.sync(RingMatrixTests.room, [invite])
        await fixture.time.settle()
        let running = fixture.time.activity.root("ledgerDeadlines.firstSegment") { _ = try? await deadlines.run() }
        let rig = RingRig(fixture: fixture, deadlines: running)
        await fixture.time.settle()
        try await fixture.reconciler.pass()
        await fixture.time.settle()
        let identifier = try await fixture.ringIdentifier()
        let end = try #require(try await rig.ring()?.endsAt)

        // Act
        try await rig.advance(by: RingMatrixTests.start.duration(to: end))

        // Assert
        let state = try fixture.center.state()
        #expect(RingMatrixTests.start.duration(to: end) == .seconds(29))
        #expect(state.adds(of: identifier).count == 2)
        #expect(!state.isDelivered(identifier))
        #expect(try await rig.ring()?.outcome == .expired)
        await rig.end()
    }
}
