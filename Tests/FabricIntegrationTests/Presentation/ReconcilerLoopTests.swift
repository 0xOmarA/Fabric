import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestTime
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
