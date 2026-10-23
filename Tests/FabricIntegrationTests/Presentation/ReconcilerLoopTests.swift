import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import Testing

/// The reconciler as the owner runs it (PN 1.8.3 triggers, 1.3.2 teardown): its loop presents a committed decision
/// after the 50 ms coalescing without anyone calling a pass, and the yielding owner's bounded last pass adds what is
/// still pending with its sound, so the next owner inherits nothing.
@Suite(.scratchDirectory, .scenarioAudit)
struct ReconcilerLoopTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")

    /// A decision committed while the loop runs is added once the change feed's wakeup has been coalesced for 50 ms,
    /// and the loop records the add. The loop is cancelled only once its record is committed: cancelled right after
    /// the add, as the test once did, its pass stops before the record (a yielding owner's last pass records it),
    /// and the row read pending at random.
    @Test func runLoopPresentsACommittedDecisionWithoutAnExplicitPass() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        let commits = fixture.feed.subscribeToEveryCommit()
        let loop = Task { try await reconciler.run() }
        _ = await fixture.time.waitForSleepers(1, on: .suspending)

        // Act
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        _ = await fixture.time.waitForSleepers(1, on: .continuous)
        fixture.time.continuous.advance(by: PresentationReconciler.coalescing)
        let recorded = try await Self.reconcilerRecord(on: commits)
        loop.cancel()
        _ = await loop.result
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let state = try fixture.center.state()

        // Assert
        #expect(recorded)
        #expect(state.adds.map(\.request.identifier) == [identifier])
        #expect(state.adds.first?.request.sound == .standard)
        #expect(try await fixture.row(identifier)?.state == .delivered)
        await fixture.release()
    }

    /// Waits, woken by each commit `subscription` delivers, until one is the reconciler's record of a pass
    /// (`PresentationReconciler.job`); `false` when the feed ends first. The deadline only guards against a hang.
    private static func reconcilerRecord(on subscription: ChangeSubscription) async throws -> Bool {
        try await Deadline.await(.seconds(30), "the loop records its pass") {
            for await _ in subscription.wakeups {
                let records = subscription.drain()
                if records.contains(where: { record in
                    guard case .job(let job, _) = record.origin else {
                        return false
                    }
                    return job == PresentationReconciler.job
                }) {
                    return true
                }
            }
            return false
        }
    }

    /// A wake that lands while a pass runs schedules one more pass, so the end of the running pass leaves the loop
    /// working (coalescing for the next one), and only once that pass ended and the loop waits for a signal again is it
    /// settled, its safety pass ahead (PN 4.4 `reconciler` line). PN-S4 once took the end of a pass begun after its mark
    /// for that point while a later signal had already scheduled the next pass, which then added every row before the
    /// yield's last pass.
    @Test func wakeDuringAPassKeepsTheLoopWorkingUntilThePassItSchedulesEnds() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        let loop = Task { try await reconciler.run() }
        _ = await fixture.time.waitForSleepers(1, on: .suspending)
        let parked = await reconciler.settlement()
        let hold = await fixture.presenter.holdNextListing()
        reconciler.wake(.wake)
        _ = await fixture.time.waitForSleepers(1, on: .continuous)
        fixture.time.continuous.advance(by: PresentationReconciler.coalescing)
        await hold.reached()

        // Act
        reconciler.wake(.wake)
        hold.release()
        _ = await fixture.time.waitForSleepers(1, on: .continuous)
        let afterThePass = await reconciler.settlement()
        fixture.time.continuous.advance(by: PresentationReconciler.coalescing)
        _ = await fixture.time.waitForSleepers(1, on: .suspending)
        let afterTheNext = await reconciler.settlement()
        loop.cancel()
        _ = await loop.result

        // Assert
        #expect(parked == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        #expect(afterThePass == .working)
        #expect(afterTheNext == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        await fixture.release()
    }

    /// A wake that arrives while the loop waits for a signal makes the loop working before it has left that wait: the
    /// suspending clock holds the wakeup of the wait's timer, so the loop stays parked where the trigger found it, and
    /// only the signal's generation, past the one the parked wait reads, says a pass is coming (PN 4.4 `reconciler`
    /// line). PN-S4 reads this moment: a settled answer here lets the test take its permission back while a pass that
    /// adds every row is still to run.
    @Test func wakeWhileTheLoopIsParkedMakesItWorkingBeforeItLeavesItsWait() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        let loop = Task { try await reconciler.run() }
        _ = await fixture.time.waitForSleepers(1, on: .suspending)
        let parked = await reconciler.settlement()
        fixture.time.suspending.holdWakeups()

        // Act
        reconciler.wake(.wake)
        let afterTheWake = await reconciler.settlement()
        fixture.time.suspending.releaseWakeups()
        loop.cancel()
        _ = await loop.result

        // Assert
        #expect(parked == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        #expect(afterTheWake == .working)
        await fixture.release()
    }

    /// A ledger commit that lands while the loop waits for a signal makes the loop working before it has left that
    /// wait, whether or not the reconciler's feed task has taken the commit yet: the suspending clock holds the wakeup
    /// of the wait's timer, so the loop stays parked, and the commit sits in the feed or has advanced the signal. This
    /// is PN-S4's flush commit arriving while the loop is still parked; once released, the loop's pass presents it.
    @Test func ledgerCommitWhileTheLoopIsParkedMakesItWorkingBeforeItLeavesItsWait() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        let commits = fixture.feed.subscribeToEveryCommit()
        let loop = Task { try await reconciler.run() }
        _ = await fixture.time.waitForSleepers(1, on: .suspending)
        let parked = await reconciler.settlement()
        fixture.time.suspending.holdWakeups()

        // Act
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        let afterTheCommit = await reconciler.settlement()
        fixture.time.suspending.releaseWakeups()
        _ = await fixture.time.waitForSleepers(1, on: .continuous)
        fixture.time.continuous.advance(by: PresentationReconciler.coalescing)
        let recorded = try await Self.reconcilerRecord(on: commits)
        loop.cancel()
        _ = await loop.result

        // Assert
        #expect(parked == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        #expect(afterTheCommit == .working)
        #expect(recorded)
        await fixture.release()
    }

    /// The yielding owner's last pass running while the loop waits for a signal makes the reconciler working: the loop
    /// is parked and nothing advanced its signal, but a pass is under way (`finalPass()` here, held in its listing), and
    /// a settled answer would let a test change what that pass does after it has begun.
    @Test func finalPassWhileTheLoopIsParkedKeepsTheReconcilerWorking() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        let loop = Task { try await reconciler.run() }
        _ = await fixture.time.waitForSleepers(1, on: .suspending)
        let parked = await reconciler.settlement()
        let hold = await fixture.presenter.holdNextListing()

        // Act
        let last = Task { await reconciler.finalPass() }
        await hold.reached()
        let duringTheLastPass = await reconciler.settlement()
        hold.release()
        await last.value
        let afterTheLastPass = await reconciler.settlement()
        loop.cancel()
        _ = await loop.result

        // Assert
        #expect(parked == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        #expect(duringTheLastPass == .working)
        #expect(afterTheLastPass == .settled(timedPassIn: PresentationReconciler.safetyInterval))
        await fixture.release()
    }

    /// A loop whose timed pass is due is working though it still waits for a signal: the suspending clock reaches the
    /// safety pass and holds the wakeup of the wait's timer, so the loop is parked with no time left, and the answer is
    /// working, not settled with zero time to its pass.
    @Test func dueTimedPassMakesTheParkedLoopWorkingBeforeItsTimerWakesIt() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        let loop = Task { try await reconciler.run() }
        _ = await fixture.time.waitForSleepers(1, on: .suspending)
        fixture.time.suspending.holdWakeups()
        fixture.time.advanceAwake(by: PresentationReconciler.safetyInterval - .seconds(1))
        let oneSecondBefore = await reconciler.settlement()

        // Act
        fixture.time.advanceAwake(by: .seconds(1))
        let due = await reconciler.settlement()
        fixture.time.suspending.releaseWakeups()
        loop.cancel()
        _ = await loop.result

        // Assert
        #expect(oneSecondBefore == .settled(timedPassIn: .seconds(1)))
        #expect(due == .working)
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
        fixture.time.advanceAwake(by: .seconds(299))
        let second = try await fixture.reconciler.pass()
        fixture.time.advanceAwake(by: .seconds(2))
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
