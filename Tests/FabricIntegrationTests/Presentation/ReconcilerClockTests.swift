import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The owner's reconciler loop on the manual clock (PN 1.8.3 triggers; BB 3.7, CR-W13-42): its feed and loop are
/// tracked tasks, its wait for a trigger or the timed pass is one `OpenedClock.wait` on awake time, and its coalescing
/// is a sleep on the continuous clock, so a test moves time by exact amounts and reads what the loop did at each.
@Suite(.scratchDirectory, .scenarioAudit)
struct ReconcilerClockTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!clock:example.org")

    /// A committed decision is added exactly 50 ms after the commit signalled the loop, and not a millisecond before:
    /// the loop wakes on the ledger commit and coalesces on the continuous clock before it passes.
    @Test func ledgerCommitIsAddedExactlyFiftyMillisecondsAfterItsSignal() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let reconciler = fixture.reconciler
        let loop = fixture.time.activity.root("notify.reconcile.test") { try? await reconciler.run() }
        await fixture.time.settle()

        // Act
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        await fixture.time.settle()
        let addsWhileCoalescing = try fixture.center.state().adds.count
        await fixture.time.advance(by: .milliseconds(49))
        let addsJustBefore = try fixture.center.state().adds.count
        await fixture.time.advance(by: .milliseconds(1))
        let addsAtFiftyMilliseconds = try fixture.center.state().adds.count
        loop.cancel()
        await loop.value

        // Assert
        #expect(addsWhileCoalescing == 0)
        #expect(addsJustBefore == 0)
        #expect(addsAtFiftyMilliseconds == 1)
        await fixture.release()
    }

    /// With nothing to do the loop's next pass is the safety pass, five minutes of awake time away, and its one sleeper
    /// waits on the suspending clock: ten minutes of machine sleep (continuous time only) leave it five minutes away,
    /// and exactly five minutes of awake time run it, after which the next one is five minutes away again.
    @Test func idleLoopPassesAgainAfterExactlyFiveMinutesOfAwakeTime() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        let reconciler = fixture.reconciler
        let loop = fixture.time.activity.root("notify.reconcile.test") { try? await reconciler.run() }
        await fixture.time.settle()
        let atStart = await reconciler.settlement()
        let firstWait = fixture.time.nextDeadline

        // Act
        await fixture.time.sleepMachine(for: .seconds(600))
        let afterMachineSleep = await reconciler.settlement()
        let waitAfterMachineSleep = fixture.time.nextDeadline
        await fixture.time.advance(by: .seconds(299))
        let justBefore = await reconciler.settlement()
        await fixture.time.advance(by: .seconds(1))
        let afterTheSafetyPass = await reconciler.settlement()
        loop.cancel()
        await loop.value

        // Assert
        #expect(atStart == .settled(timedPassIn: .seconds(300)))
        #expect(firstWait == ManualDeadline(on: .suspending, at: .seconds(300), after: .seconds(300)))
        #expect(afterMachineSleep == .settled(timedPassIn: .seconds(300)))
        #expect(waitAfterMachineSleep == ManualDeadline(on: .suspending, at: .seconds(300), after: .seconds(300)))
        #expect(justBefore == .settled(timedPassIn: .seconds(1)))
        #expect(afterTheSafetyPass == .settled(timedPassIn: .seconds(300)))
        await fixture.release()
    }
}
