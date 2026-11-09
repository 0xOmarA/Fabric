import FabricCore
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// When the ledger's deadline timer starts watching for the lease's first final segment (PN 1.3.5, PN 1.9 "Owner
/// change"): from when it is built with the owner, before the lease starts its sync loop, and not from when its own
/// loop first runs. The lease's first `/sync` asks the server not to wait, so its final segment can commit before the
/// timer's task has run. A run that failed leaves the watch to the supervisor's next run of the same timer. The
/// production `LedgerDeadlines` runs on `RingRig`'s fixture and manual clock.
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

    /// The timer's first run fails before the lease's first final segment: a deadline it inherited (a message that was
    /// waiting for its key under the previous owner) is due at once, and its commit fails. That run's cancellation ended
    /// the latch's wait for the first segment, so the next run of the same timer can only see the segment among the
    /// commits it reads. Bob's 30 s call invite then arrives in a final segment: the ring re-alerts once, after 25 s of
    /// awake time, and ends as `expired` at its end (29 s after the invite reached the homeserver). A run that relied on
    /// the latch alone would never resume rings, and the ring would ring on with no deadline.
    @Test
    func aRunAfterOneThatFailedBeforeTheFirstSegmentResumesRingsAtALaterFinalSegment() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        fixture.homeserver.set(RingMatrixTests.start)
        try await fixture.createRoom(RingMatrixTests.room, members: [RingMatrixTests.bob])
        try await fixture.sync(RingMatrixTests.room, [Self.undecryptable("$sealed", from: RingMatrixTests.bob)])
        let deadlines = LedgerDeadlines(
            ledger: fixture.ledger, writer: fixture.writer, readers: fixture.readers, feed: fixture.feed, homeserver: fixture.homeserver,
            time: fixture.time.timeSource)
        let failing = CrashScopeRule(name: "store.beforeCommit", match: .every, action: .fail)
        let world = fixture.store.paths.store.deletingLastPathComponent()
        let firstRun = await CrashPoints.withRules([failing], world: world) { scope in
            let run = fixture.time.activity.root("ledgerDeadlines.failedRun") { () async -> Bool in
                do {
                    try await deadlines.run()
                    return false
                } catch {
                    return true
                }
            }
            await fixture.time.settle()
            run.cancel()
            return (failed: await run.value, commits: scope.occurrences(of: "store.beforeCommit"))
        }
        let running = fixture.time.activity.root("ledgerDeadlines.nextRun") { _ = try? await deadlines.run() }
        let rig = RingRig(fixture: fixture, deadlines: running)
        await fixture.time.settle()
        var invite = PosterEvent.invite("$call", from: RingMatrixTests.bob, call: "c1", lifetime: 30_000)
        invite.age = 1_000
        try await rig.sync(RingMatrixTests.room, [invite])
        let identifier = try await fixture.ringIdentifier()
        let end = try #require(try await rig.ring()?.endsAt)

        // Act
        try await rig.advance(by: RingMatrixTests.start.duration(to: end))

        // Assert
        let state = try fixture.center.state()
        #expect(firstRun.failed)
        #expect(firstRun.commits == 1)
        #expect(RingMatrixTests.start.duration(to: end) == .seconds(29))
        #expect(state.adds(of: identifier).count == 2)
        #expect(!state.isDelivered(identifier))
        #expect(try await rig.ring()?.outcome == .expired)
        await rig.end()
    }

    /// As above, and Bob's invite arrives in a final segment that commits after the failed run ended and before the
    /// supervisor's next run starts: the next run's commit subscription is newer than that segment, so only the first
    /// segment's latch, which the failed run kept registered, can tell it the segment committed. The ring still re-alerts
    /// once, after 25 s of awake time, and ends as `expired` at its end. A failed run that left the latch, or a next run
    /// that did not read the latch it found set, would never resume rings, and the ring would ring on with no deadline.
    @Test
    func aRunAfterOneThatFailedResumesRingsAtAFinalSegmentCommittedBetweenTheRuns() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        fixture.homeserver.set(RingMatrixTests.start)
        try await fixture.createRoom(RingMatrixTests.room, members: [RingMatrixTests.bob])
        try await fixture.sync(RingMatrixTests.room, [Self.undecryptable("$sealed", from: RingMatrixTests.bob)])
        let deadlines = LedgerDeadlines(
            ledger: fixture.ledger, writer: fixture.writer, readers: fixture.readers, feed: fixture.feed, homeserver: fixture.homeserver,
            time: fixture.time.timeSource)
        let failing = CrashScopeRule(name: "store.beforeCommit", match: .every, action: .fail)
        let world = fixture.store.paths.store.deletingLastPathComponent()
        let firstRun = await CrashPoints.withRules([failing], world: world) { scope in
            let run = fixture.time.activity.root("ledgerDeadlines.failedRun") { () async -> Bool in
                do {
                    try await deadlines.run()
                    return false
                } catch {
                    return true
                }
            }
            await fixture.time.settle()
            run.cancel()
            return (failed: await run.value, commits: scope.occurrences(of: "store.beforeCommit"))
        }
        var invite = PosterEvent.invite("$call", from: RingMatrixTests.bob, call: "c1", lifetime: 30_000)
        invite.age = 1_000
        try await fixture.sync(RingMatrixTests.room, [invite])
        await fixture.time.settle()
        let running = fixture.time.activity.root("ledgerDeadlines.nextRun") { _ = try? await deadlines.run() }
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
        #expect(firstRun.failed)
        #expect(firstRun.commits == 1)
        #expect(RingMatrixTests.start.duration(to: end) == .seconds(29))
        #expect(state.adds(of: identifier).count == 2)
        #expect(!state.isDelivered(identifier))
        #expect(try await rig.ring()?.outcome == .expired)
        await rig.end()
    }

    /// An encrypted message from `sender` that stays undecryptable: the fixture decrypts nothing.
    private static func undecryptable(_ id: String, from sender: UserId) -> PosterEvent {
        PosterEvent(
            id: try! EventId(id), sender: sender, type: "m.room.encrypted",
            content: ["algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AAAA", "session_id": "S", "device_id": "D"])
    }
}
