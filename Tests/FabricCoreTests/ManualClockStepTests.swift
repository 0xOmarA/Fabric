import FabricCore
@testable import FabricTestTime
import Synchronization
import Testing

/// The steps of a manual clock's advance against sleepers that arrive while it runs (backbone 3.7): a sleeper parked
/// between two steps wakes at its deadline, a task still running when the advance starts parks its sleepers before the
/// clocks move, and an advance moves the clocks by exactly its duration. Each case builds its interleaving: the probe
/// of `ClockSteps` runs in the gap between two steps, and a task on the main actor cannot run before the advance, which
/// runs on the test's actor, first waits.
struct ManualClockStepTests {
    /// Two sleepers parked after the stepper finished a step and before it takes the next, at 50 ms and 100 ms while the
    /// advance has 7.8 s to go, wake at their deadlines in that advance; the advance ends at 7.8 s, and an advance by
    /// zero then moves nothing. A stepper that read the sleepers, let them park and then moved passed both: they stayed
    /// parked behind the clock, and the next advance by zero counted their negative distances as time left to move and
    /// moved the clock 15.45 s (7.75 s + 7.70 s late).
    @Test func sleepersParkedBetweenTwoStepsWakeAtTheirDeadlinesAndTheAdvanceMovesExactlyItsDuration() async {
        // Arrange
        let time = ManualTimeSource()
        let readings = TimeRecorder([Duration]())
        let probe = ProbeOnce {
            for (index, milliseconds) in [50, 100].enumerated() {
                time.activity.root("arrival \(milliseconds)") {
                    try? await time.continuous.sleep(until: ManualClock.Instant(offset: .milliseconds(milliseconds)), tolerance: nil)
                    readings.update { $0.append(time.continuous.now.offset) }
                }
                await time.continuous.sleepers(atLeast: index + 1)
            }
        }
        time.steps.probe { await probe.run() }

        // Act
        await time.advance(by: .milliseconds(7_800))
        let afterTheAdvance = time.continuous.now.offset
        await time.advance(by: .zero)

        // Assert
        #expect(readings.value == [.milliseconds(50), .milliseconds(100)])
        #expect(afterTheAdvance == .milliseconds(7_800))
        #expect(time.continuous.now.offset == .milliseconds(7_800))
        #expect(time.suspending.now.offset == .milliseconds(7_800))
        #expect(time.sleeperCount == 0)
        #expect(time.activity.snapshot?.live == 0)
    }

    /// A tracked task that is still to run when the advance starts (here, waiting for the main actor the test holds)
    /// reaches its sleep before the clocks move: its 50 ms sleep wakes in that advance, reading 50 ms. Moved at once,
    /// the clocks reached 7.8 s before it ran, and its sleep parked 50 ms after that, past the advance.
    @MainActor
    @Test func anAdvanceMovesTheClocksOnlyOnceTheWorkStartedBeforeItReachedItsWaits() async {
        // Arrange
        let time = ManualTimeSource()
        let readings = TimeRecorder([Duration]())
        time.activity.root("still to run") { await Self.sleepFiftyMilliseconds(on: time, into: readings) }

        // Act
        await time.advance(by: .milliseconds(7_800))

        // Assert
        #expect(readings.value == [.milliseconds(50)])
        #expect(time.continuous.now.offset == .milliseconds(7_800))
        #expect(time.sleeperCount == 0)
        #expect(time.activity.snapshot?.live == 0)
    }

    /// Sleeps 50 ms on the main actor and records the clock's reading when it wakes.
    @MainActor
    private static func sleepFiftyMilliseconds(on time: ManualTimeSource, into readings: TimeRecorder<[Duration]>) async {
        try? await time.continuous.sleep(for: .milliseconds(50))
        readings.update { $0.append(time.continuous.now.offset) }
    }

    /// The same two late sleepers parked on one member of a timeline between two of its steps wake at their deadlines,
    /// and the timeline's advance moves the server and the member by exactly its duration.
    @Test func aTimelineWakesSleepersParkedBetweenTwoStepsAtTheirDeadlinesAndMovesExactlyItsDuration() async {
        // Arrange
        let server = ManualTimeSource()
        let member = ManualTimeSource()
        let readings = TimeRecorder([Duration]())
        let probe = ProbeOnce {
            for (index, milliseconds) in [50, 100].enumerated() {
                member.activity.root("arrival \(milliseconds)") {
                    try? await member.continuous.sleep(until: ManualClock.Instant(offset: .milliseconds(milliseconds)), tolerance: nil)
                    readings.update { $0.append(member.continuous.now.offset) }
                }
                await member.continuous.sleepers(atLeast: index + 1)
            }
        }
        member.steps.probe { await probe.run() }
        let moves = [TimelineMove(server, .awake), TimelineMove(member, .awake)]
        let settle = {
            await server.settle()
            await member.settle()
        }

        // Act
        await ManualTimeline.advance(moves, by: .milliseconds(7_800), order: .registration, settle: settle)
        await ManualTimeline.advance(moves, by: .zero, order: .registration, settle: settle)

        // Assert
        #expect(readings.value == [.milliseconds(50), .milliseconds(100)])
        #expect(member.continuous.now.offset == .milliseconds(7_800))
        #expect(server.continuous.now.offset == .milliseconds(7_800))
        #expect(member.sleeperCount == 0)
    }
}

/// A step probe that runs `body` the first time it is called and does nothing after.
private final class ProbeOnce: Sendable {
    /// What the first call runs.
    private let body: @Sendable () async -> Void
    /// Whether it ran.
    private let ran = Mutex(false)

    /// A probe that runs `body` once.
    init(_ body: @escaping @Sendable () async -> Void) {
        self.body = body
    }

    /// Runs `body` on the first call.
    func run() async {
        let first = ran.withLock { ran in
            defer { ran = true }
            return !ran
        }
        if first {
            await body()
        }
    }
}
