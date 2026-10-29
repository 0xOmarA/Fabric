import FabricCore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The engine's waits are tracked waits on its injected clock (backbone 3.7, CR-W13-37): its backoff races the stop
/// switch on an `OpenedClock` of the manual source, so a test that settles the source finds the engine parked at the
/// deadline with nothing busy, moves time by exactly the backoff, and stops it through the switch. A raw task group,
/// a raw continuation or a sleep on another clock would keep the engine busy, and `settle()` would never return.
@Suite(.scratchDirectory)
struct SyncEngineManualClockTests {
    /// The third immediate empty long poll backs off 1 s and the fourth 2 s (DC 6.3 step 6): the engine parks on the
    /// manual clock after four requests (the skeleton and three long polls) and after five once the clock moved 1 s,
    /// and a terminating stop ends the parked wait at once.
    @Test func nonAdvancingBackoffParksOnTheManualClockUntilItIsAdvanced() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        let time = ManualTimeSource()
        let observer = LoopObserver()
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: local.parts(observer: observer, time: time.timeSource), stop: stop)
        let run = time.activity.throwingRoot("sync.engine") { try await engine.run() }
        await time.settle()
        let firstDeadline = time.nextDeadline
        let requestsBeforeAdvance = local.server.requests.count

        // Act
        await time.advance(by: .seconds(1))
        let secondDeadline = time.nextDeadline
        let requestsAfterAdvance = local.server.requests.count
        let busyWhileParked = time.activity.snapshot?.busy
        stop.request(.terminating)
        let reason = try await run.value

        // Assert
        #expect(firstDeadline == ManualDeadline(on: .continuous, at: .seconds(1), after: .seconds(1)))
        #expect(requestsBeforeAdvance == 4)
        #expect(secondDeadline == ManualDeadline(on: .continuous, at: .seconds(3), after: .seconds(2)))
        #expect(requestsAfterAdvance == 5)
        #expect(busyWhileParked == 0)
        #expect(observer.recordedActivities.filter { $0 == .backingOff(.nonAdvancing(consecutive: 3)) }.count == 1)
        #expect(observer.recordedActivities.filter { $0 == .backingOff(.nonAdvancing(consecutive: 4)) }.count == 1)
        #expect(reason == .terminating)
        #expect(time.sleeperCount == 0)
        #expect(time.activity.snapshot?.imbalances == 0)
    }
}
