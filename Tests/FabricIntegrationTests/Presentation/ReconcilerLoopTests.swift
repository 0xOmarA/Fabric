import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import Testing

/// The reconciler as the owner runs it (PN 1.8.3 triggers, 1.3.2 teardown): its loop presents a committed decision
/// after the 50 ms coalescing without anyone calling a pass, its settlement (PN 4.4 `reconciler` line) reads working
/// from the moment a trigger, a commit, a pass or a due timed pass makes work, and the yielding owner's bounded last
/// pass adds what is still pending with its sound, so the next owner inherits nothing.
///
/// The loop runs as a tracked root of the fixture's manual clock, so `settle()` returns once it is parked, and a test
/// that must catch it parked after a trigger holds the suspending clock's wakeups: the trigger ends the loop's wait for
/// a signal, but the wait's timer child, cancelled with it, stays held, so the loop is still inside that wait when the
/// test reads its settlement (docs/TESTING.md 2).
@Suite(.scratchDirectory, .scenarioAudit)
struct ReconcilerLoopTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")

    /// A decision committed while the loop waits is added once the loop has coalesced for 50 ms, and the loop's record
    /// of that add is the one commit of the reconciler's job: the wait for the delivered row continues at each commit of
    /// the change feed and fails at once if the owner's work goes idle without it (`CommitWait`), and the feed's commits
    /// hold exactly one of `PresentationReconciler.job`. Nothing calls a pass.
    @Test func loopPresentsACommittedDecisionAtTheCommitContinuation() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        let loop = fixture.time.activity.root("notify.reconcile.test") { try? await reconciler.run() }
        await fixture.time.settle()
        let commits = fixture.feed.subscribeToEveryCommit()

        // Act
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        await fixture.time.settle()
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let whileCoalescing = try await fixture.row(identifier)?.state
        await fixture.time.advance(by: PresentationReconciler.coalescing)
        let delivered = try await CommitWait.until(feed: fixture.feed, idle: fixture.time.activity) { () async throws -> PresentedRow? in
            guard let row = try await fixture.row(identifier), row.state == .delivered else {
                return nil
            }
            return row
        }
        let records = PosterFixture.commits(of: PresentationReconciler.job, drainedFrom: commits)
        let state = try fixture.center.state()
        loop.cancel()
        await loop.value

        // Assert
        #expect(whileCoalescing == .pending)
        #expect(delivered.state == .delivered)
        #expect(records == 1)
        #expect(state.adds.map(\.request.identifier) == [identifier])
        #expect(state.adds.first?.request.sound == .standard)
        await fixture.release()
    }

    /// A wake that lands while a pass is held in its listing schedules one more pass: when the held pass ends the loop is
    /// coalescing for the next one and reads working, and only once that pass ended and the loop waits for a signal
    /// again is it settled with its safety pass ahead. PN-S4 once took the end of a pass for that point while a later
    /// signal had already scheduled the next pass, which then added every row before the yield's last pass.
    @Test func wakeDuringAHeldPassKeepsTheLoopWorkingUntilThePassItSchedulesHasEnded() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        let loop = fixture.time.activity.root("notify.reconcile.test") { try? await reconciler.run() }
        await fixture.time.settle()
        let parked = await reconciler.settlement()
        let hold = await fixture.presenter.holdNextListing()
        reconciler.wake(.wake)
        await fixture.time.settle()
        await fixture.time.advance(by: PresentationReconciler.coalescing)
        await hold.reached()

        // Act
        reconciler.wake(.wake)
        hold.release()
        await fixture.time.settle()
        let afterTheHeldPass = await reconciler.settlement()
        await fixture.time.advance(by: PresentationReconciler.coalescing)
        let afterTheNextPass = await reconciler.settlement()
        loop.cancel()
        await loop.value

        // Assert
        #expect(parked == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        #expect(afterTheHeldPass == .working)
        #expect(afterTheNextPass == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        await fixture.release()
    }

    /// A wake that arrives while the loop waits for a signal makes it working before it has left that wait: with the
    /// suspending clock's wakeups held the loop stays parked where the trigger found it, and only the signal's
    /// generation, past the one the parked wait reads, says a pass is coming. Released, the loop coalesces (still
    /// working) and after its pass is settled again. PN-S4 reads this moment: a settled answer here lets the test take
    /// its permission back while a pass that adds every row is still to run.
    @Test func wakeWhileTheLoopIsHeldInItsWaitReadsWorkingUntilItsPassHasRun() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        let reconciler = fixture.reconciler
        let loop = fixture.time.activity.root("notify.reconcile.test") { try? await reconciler.run() }
        await fixture.time.settle()
        let parked = await reconciler.settlement()
        fixture.time.suspending.holdWakeups()

        // Act
        reconciler.wake(.wake)
        await fixture.time.settle()
        let heldInItsWait = await reconciler.settlement()
        await fixture.time.suspending.releaseWakeups()
        let coalescing = await reconciler.settlement()
        await fixture.time.advance(by: PresentationReconciler.coalescing)
        let afterItsPass = await reconciler.settlement()
        loop.cancel()
        await loop.value

        // Assert
        #expect(parked == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        #expect(heldInItsWait == .working)
        #expect(coalescing == .working)
        #expect(afterItsPass == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        await fixture.release()
    }

    /// A ledger commit that lands while the loop waits for a signal makes it working before it has left that wait,
    /// whether or not the reconciler's feed task has taken the commit yet: the suspending clock's wakeups are held, so
    /// the loop stays parked, and the commit sits in the feed or has advanced the signal. This is PN-S4's flush commit
    /// arriving while the loop is parked; released, the loop's pass presents it and its record commits.
    @Test func ledgerCommitWhileTheLoopIsHeldInItsWaitReadsWorkingAndIsPresentedOnRelease() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        let loop = fixture.time.activity.root("notify.reconcile.test") { try? await reconciler.run() }
        await fixture.time.settle()
        let parked = await reconciler.settlement()
        fixture.time.suspending.holdWakeups()

        // Act
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        await fixture.time.settle()
        let heldInItsWait = await reconciler.settlement()
        let addsWhileHeld = try fixture.center.state().adds.count
        let commits = fixture.feed.subscribeToEveryCommit()
        await fixture.time.suspending.releaseWakeups()
        await fixture.time.advance(by: PresentationReconciler.coalescing)
        let records = PosterFixture.commits(of: PresentationReconciler.job, drainedFrom: commits)
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let adds = try fixture.center.state().adds.map(\.request.identifier)
        loop.cancel()
        await loop.value

        // Assert
        #expect(parked == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        #expect(heldInItsWait == .working)
        #expect(addsWhileHeld == 0)
        #expect(records == 1)
        #expect(adds == [identifier])
        await fixture.release()
    }

    /// The yielding owner's last pass running while the loop waits for a signal makes the reconciler working: the loop
    /// is parked and nothing advanced its signal, but a pass is under way (`finalPass()`, held in its listing), and a
    /// settled answer would let a test change what that pass does after it has begun. Once it has returned, the parked
    /// loop is settled again with its whole safety interval ahead.
    @Test func heldFinalPassWhileTheLoopIsParkedReadsWorkingUntilItReturns() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        let loop = fixture.time.activity.root("notify.reconcile.test") { try? await reconciler.run() }
        await fixture.time.settle()
        let parked = await reconciler.settlement()
        let hold = await fixture.presenter.holdNextListing()

        // Act
        let last = fixture.time.activity.root("test.finalPass") { await reconciler.finalPass() }
        await hold.reached()
        let duringTheLastPass = await reconciler.settlement()
        hold.release()
        await last.value
        await fixture.time.settle()
        let afterTheLastPass = await reconciler.settlement()
        loop.cancel()
        await loop.value

        // Assert
        #expect(parked == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        #expect(duringTheLastPass == .working)
        #expect(afterTheLastPass == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        await fixture.release()
    }

    /// A loop whose timed pass is due is working though it still waits for a signal: with the suspending clock's
    /// wakeups held, awake time reaches the safety pass and the wait's timer stays parked with no time left, so the
    /// answer is working, never settled with zero time to its pass; a second earlier it is settled with one second left.
    /// Released, the safety pass runs and the next one is a whole interval away.
    @Test func dueSafetyPassHeldOnTheSuspendingClockReadsWorkingBeforeItsTimerWakesTheLoop() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        let reconciler = fixture.reconciler
        let loop = fixture.time.activity.root("notify.reconcile.test") { try? await reconciler.run() }
        await fixture.time.settle()
        fixture.time.suspending.holdWakeups()
        await fixture.time.advance(by: PresentationReconciler.safetyInterval - .seconds(1))
        let oneSecondBefore = await reconciler.settlement()

        // Act
        await fixture.time.advance(by: .seconds(1))
        let due = await reconciler.settlement()
        await fixture.time.suspending.releaseWakeups()
        let afterTheSafetyPass = await reconciler.settlement()
        loop.cancel()
        await loop.value

        // Assert
        #expect(oneSecondBefore == .settled(timedPassIn: .seconds(1)))
        #expect(due == .working)
        #expect(afterTheSafetyPass == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        await fixture.release()
    }

    /// A ledger commit the change feed delivered and no one took yet makes the signal not quiet whether or not the
    /// reconciler's feed task ran since: the check takes the records and advances the generation as the task would, so
    /// a settled answer never hides a commit whose pass is still to come. A wakeup the feed buffered for records already
    /// taken then advances nothing, so it costs no pass after a settled answer.
    @Test func deliveredLedgerCommitIsAbsorbedOnceAndKeepsTheSignalFromBeingQuiet() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let signal = ReconcileSignal()
        let subscription = fixture.feed.subscribe([.notificationLedger])

        // Act
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        let quietWithTheCommit = signal.isQuiet(since: 0, absorbing: subscription)
        let quietAfterwards = signal.isQuiet(since: 1, absorbing: subscription)
        signal.absorb(subscription)
        let generation = signal.generation

        // Assert
        #expect(!quietWithTheCommit)
        #expect(quietAfterwards)
        #expect(generation == 1)
        await fixture.release()
    }

    /// A presenter that fails every listing for five minutes of awake time while a row is pending makes the poster
    /// `stalled`, with growing retry delays; the next pass that completes reports it progressing again.
    @Test func presenterFailingForFiveMinutesWithRowsPendingStallsAndRecovers() async throws {
        // Arrange
        let health = RecordingPosterHealth()
        let fixture = try await PosterFixture.make(health: health)
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        await fixture.presenter.failListings(Array(repeating: .unavailable(.timedOut), count: 3))

        // Act
        let first = try await fixture.reconciler.pass()
        await fixture.time.advance(by: .seconds(299))
        let second = try await fixture.reconciler.pass()
        await fixture.time.advance(by: .seconds(2))
        try await fixture.reconciler.pass()
        let recovered = try await fixture.reconciler.pass()
        let reports = await health.reports

        // Assert
        #expect(first.plan == nil)
        #expect(second.plan == nil)
        guard case .retry(let firstDelay) = first.next, case .retry(let secondDelay) = second.next else {
            Issue.record("expected retries, got \(first.next) and \(second.next)")
            return
        }
        #expect(firstDelay <= .seconds(2))
        #expect(secondDelay <= .seconds(4))
        #expect(recovered.added.count == 1)
        #expect(reports == [.stalled, .progressing])
        await fixture.release()
    }

    /// After the loop is cancelled, the last pass adds the pending row with its sound and records it, and the next
    /// owner's first pass adds nothing.
    @Test func yieldingOwnersFinalPassLeavesNothingPendingForTheNextOwner() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)

        // Act
        await fixture.reconciler.finalPass()
        let next = try await fixture.reopened()
        let inherited = try await next.reconciler.pass()
        let adds = try next.center.state().adds(of: identifier)

        // Assert
        #expect(adds.count == 1)
        #expect(adds.first?.request.sound == .standard)
        #expect(inherited.added.isEmpty)
        #expect(try await next.row(identifier)?.state == .delivered)
        await next.release()
    }

    /// A pass of the loop whose task is cancelled while its delivered list is read (the owner yields) stops there:
    /// it opens no payload, adds and records nothing, and the rows stay pending for the last pass, so a yield waits
    /// for one pass over a backlog, not two (backbone 9.1 handover budget, PN 1.3.2). Before, the cancelled pass went
    /// on to read the live rows and open the payloads of its 64 adds before it noticed.
    @Test func cancelledLoopPassStopsAfterItsListing() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, (0..<100).map { .text("$m\($0)", from: Self.bob, "message \($0)") })
        let hold = await fixture.presenter.holdNextListing()
        let before = fixture.readerKeys.readCount
        let reconciler = fixture.reconciler
        let loop = Task { try await reconciler.run() }
        await hold.reached()

        // Act
        loop.cancel()
        hold.release()
        _ = await loop.result
        let opened = fixture.readerKeys.readCount - before
        let state = try fixture.center.state()
        let pending = try await fixture.presented().filter { $0.row.state == .pending }

        // Assert
        #expect(opened == 0)
        #expect(state.adds.isEmpty)
        #expect(pending.count == 100)
        await fixture.release()
    }
}

/// A health model that records the poster's reports.
actor RecordingPosterHealth: PosterHealthSink {
    /// The reports, oldest first.
    private(set) var reports: [PosterProgress] = []

    /// Records a report.
    func posterProgressChanged(_ progress: PosterProgress, account: AccountKey) async {
        reports.append(progress)
    }
}
