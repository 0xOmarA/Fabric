import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The `now` of the owner's notification jobs is the injected continuous clock's reading (backbone 3.7, CR-W6-4): the
/// ledger judges a ring's time since receipt and the late-sound window as a transaction's `now` minus an earlier
/// receipt, so a deadline or a reconciler record committed after the process clock jumped (a machine sleep in a test
/// host) must begin at the jumped instant, never at the system clock behind it.
///
/// The ledger's deadlines run as a tracked root of the fixture's manual clock: `settle()` returns once they have
/// subscribed and parked, and a machine sleep wakes their timer at its deadline, so the commit's beginning is an exact
/// reading of the injected continuous clock (docs/TESTING.md 2).
@Suite(.scratchDirectory, .scenarioAudit)
struct JobClockTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")

    /// A ringing call's end is a timer of the ledger's deadlines on the continuous clock: an hour of machine sleep wakes
    /// it at its deadline, and the deadlines job commits the end then, beginning exactly that far into the sleep on the
    /// injected clock (the system clock behind it has hardly moved). Before the sleep nothing of the job is committed.
    @Test func ringEndCommittedDuringAMachineSleepBeginsAtItsDeadlineOnTheInjectedClock() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        fixture.homeserver.set(ServerInstant(milliseconds: 1_700_000_000_000))
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.invite("$call", from: Self.bob, call: "c1")])
        let deadlines = LedgerDeadlines(
            ledger: fixture.ledger, writer: fixture.writer, readers: fixture.readers, feed: fixture.feed, homeserver: fixture.homeserver,
            time: fixture.time.timeSource)
        let running = fixture.time.activity.root("ledgerDeadlines.test") { try? await deadlines.run() }
        await fixture.time.settle()
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "are you there")])
        await fixture.time.settle()
        let ringEnd = try #require(fixture.time.continuous.nextDeadline)
        let before = fixture.jobs.beginnings(of: NotificationLedger.deadlinesJob).count
        let start = fixture.time.timeSource.continuousNow

        // Act
        await fixture.time.sleepMachine(for: .seconds(3_600))
        let beginnings = fixture.jobs.beginnings(of: NotificationLedger.deadlinesJob).map { start.duration(to: $0) }
        running.cancel()
        await running.value

        // Assert
        #expect(ringEnd.after > .zero && ringEnd.after < .seconds(3_600))
        #expect(before == 0)
        #expect(beginnings == [ringEnd.after])
        await fixture.release()
    }

    /// A ring a previous owner left open, whose end passed while the machine slept an hour, is ended by the new owner's
    /// ring resumption at its first final segment, in a commit that begins at the moved instant of the injected clock.
    @Test func ringResumedAfterAnHourOfMachineSleepCommitsItsEndAtTheMovedInstant() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        fixture.homeserver.set(ServerInstant(milliseconds: 1_700_000_000_000))
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.invite("$call", from: Self.bob, call: "c1")])
        fixture.homeserver.set(ServerInstant(milliseconds: 1_700_003_600_000))
        let deadlines = LedgerDeadlines(
            ledger: fixture.ledger, writer: fixture.writer, readers: fixture.readers, feed: fixture.feed, homeserver: fixture.homeserver,
            time: fixture.time.timeSource)
        let running = fixture.time.activity.root("ledgerDeadlines.test") { try? await deadlines.run() }
        await fixture.time.settle()
        let start = fixture.time.timeSource.continuousNow
        await fixture.time.sleepMachine(for: .seconds(3_600))
        let beforeTheSegment = fixture.jobs.beginnings(of: NotificationLedger.deadlinesJob).count

        // Act
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "are you there")])
        await fixture.time.settle()
        let beginnings = fixture.jobs.beginnings(of: NotificationLedger.deadlinesJob).map { start.duration(to: $0) }
        running.cancel()
        await running.value

        // Assert
        #expect(beforeTheSegment == 0)
        #expect(beginnings == [.seconds(3_600)])
        await fixture.release()
    }

    /// A dismissal the reconciler learns after an hour of machine sleep is recorded at the moved instant.
    @Test func reconcilerRecordBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        try await fixture.reconciler.pass()
        try fixture.center.dismiss(try await fixture.identifier(of: try EventId("$m1"), in: Self.room))
        let start = fixture.time.timeSource.continuousNow
        await fixture.time.sleepMachine(for: .seconds(3_600))

        // Act
        let outcome = try await fixture.reconciler.pass()

        // Assert
        #expect(outcome.plan?.dismissals.count == 1)
        #expect(fixture.jobs.beginnings(of: PresentationReconciler.job).map { start.duration(to: $0) } == [.seconds(3_600)])
        await fixture.release()
    }
}
