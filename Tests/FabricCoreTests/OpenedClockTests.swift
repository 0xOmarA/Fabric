import FabricCore
import Synchronization
import Testing

/// `OpenedClock`, `ClockReading`, `JitterSource`, `DiagnosticDuration` and `TimeSource.activity` (backbone 3.7,
/// CR-W13-19): readings move exactly with the clock, `wait(until:or:since:)` ends on whichever of the deadline and the
/// signal comes first and releases the other, and a sleep on the system clock is an external wait its cancellation
/// ends. Time moves only when a test steps its clock.
struct OpenedClockTests {
    /// Readings and elapsed time move exactly as the clock moves, measured from the moment the clock was opened.
    @Test func readingsMoveExactlyWithTheClockFromItsOpening() {
        // Arrange
        let clock = StepClock()
        clock.advance(by: .seconds(30))
        let opened = OpenedClock(clock, activity: .untracked)

        // Act
        clock.advance(by: .seconds(90))

        // Assert
        #expect(opened.elapsed() == .seconds(90))
        #expect(opened.now == ClockReading(sinceOrigin: .seconds(90)))
    }

    /// Readings add, subtract and order by their distance from the origin.
    @Test func readingsAddSubtractAndOrderByDistanceFromTheOrigin() {
        // Arrange
        let start = ClockReading(sinceOrigin: .seconds(5))

        // Act
        let later = start.advanced(by: .milliseconds(1_500))

        // Assert
        #expect(later == ClockReading(sinceOrigin: .milliseconds(6_500)))
        #expect(start.duration(to: later) == .milliseconds(1_500))
        #expect(later.duration(to: start) == .milliseconds(-1_500))
        #expect(start < later)
    }

    /// A sleep returns when the clock reaches its deadline, and not before.
    @Test func sleepReturnsWhenTheClockReachesItsDeadline() async throws {
        // Arrange
        let activity = Activity.tracked()
        let clock = StepClock()
        let opened = OpenedClock(clock, activity: activity)
        let sleeper = activity.throwingRoot("sleeper") { try await opened.sleep(for: .seconds(10)) }
        await activity.quiescent()

        // Act
        clock.advance(by: .seconds(9))
        await activity.quiescent()
        let early = clock.sleeperCount
        clock.advance(by: .seconds(1))
        try await sleeper.value

        // Assert
        #expect(early == 1)
        #expect(clock.sleeperCount == 0)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// A signal whose generation already moved ends the wait at once: nothing sleeps and no child task starts.
    @Test func waitOnAMovedSignalReturnsSignalledWithoutSleeping() async {
        // Arrange
        let activity = Activity.tracked()
        let clock = StepClock()
        let opened = OpenedClock(clock, activity: activity)
        let signal = WakeSignal()
        signal.notify()

        // Act
        let root = activity.root("loop") {
            await opened.wait(until: ClockReading(sinceOrigin: .seconds(10)), or: signal, since: 0)
        }
        let wake = await root.value

        // Assert
        #expect(wake == .signalled)
        #expect(clock.sleepsStarted == 0)
        #expect(activity.snapshot?.quiescences == 1)
    }

    /// A deadline already passed ends the wait at once with `.deadline`.
    @Test func waitOnAPassedDeadlineReturnsDeadlineWithoutSleeping() async {
        // Arrange
        let activity = Activity.tracked()
        let clock = StepClock()
        let opened = OpenedClock(clock, activity: activity)
        clock.advance(by: .seconds(11))

        // Act
        let root = activity.root("loop") {
            await opened.wait(until: ClockReading(sinceOrigin: .seconds(10)), or: WakeSignal(), since: 0)
        }
        let wake = await root.value

        // Assert
        #expect(wake == .deadline)
        #expect(clock.sleepsStarted == 0)
    }

    /// A notify during the wait ends it with `.signalled` and cancels the sleep, which leaves the clock.
    @Test func signalDuringTheWaitEndsItAndReleasesTheSleep() async {
        // Arrange
        let activity = Activity.tracked()
        let clock = StepClock()
        let opened = OpenedClock(clock, activity: activity)
        let signal = WakeSignal()
        let root = activity.root("loop") { await opened.wait(for: .seconds(10), or: signal, since: 0) }
        await activity.quiescent()
        let waiting = activity.snapshot

        // Act
        signal.notify()
        let wake = await root.value

        // Assert
        #expect(waiting?.parked == ["loop", "loop.deadline", "loop.signal"])
        #expect(wake == .signalled)
        #expect(clock.sleeperCount == 0)
        #expect(signal.waiterCount == 0)
        #expect(activity.snapshot?.live == 0)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// The deadline during the wait ends it with `.deadline` and cancels the signal waiter.
    @Test func deadlineDuringTheWaitEndsItAndReleasesTheSignalWaiter() async {
        // Arrange
        let activity = Activity.tracked()
        let clock = StepClock()
        let opened = OpenedClock(clock, activity: activity)
        let signal = WakeSignal()
        let root = activity.root("loop") { await opened.wait(for: .seconds(10), or: signal, since: 0) }
        await activity.quiescent()

        // Act
        clock.advance(by: .seconds(10))
        let wake = await root.value

        // Assert
        #expect(wake == .deadline)
        #expect(signal.waiterCount == 0)
        #expect(clock.sleeperCount == 0)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// Cancelling the waiting task ends the wait with `.cancelled` and releases both the sleep and the signal waiter.
    @Test func cancelledWaitReturnsCancelledAndReleasesBoth() async {
        // Arrange
        let activity = Activity.tracked()
        let clock = StepClock()
        let opened = OpenedClock(clock, activity: activity)
        let signal = WakeSignal()
        let root = activity.root("loop") { await opened.wait(for: .seconds(10), or: signal, since: 0) }
        await activity.quiescent()

        // Act
        root.cancel()
        let wake = await root.value

        // Assert
        #expect(wake == .cancelled)
        #expect(signal.waiterCount == 0)
        #expect(clock.sleeperCount == 0)
        #expect(activity.snapshot?.live == 0)
    }

    /// On the system's continuous clock a sleep is an external wait named `SystemSleep`, and cancelling it ends the wait
    /// at once with `CancellationError`, long before its deadline.
    @Test func systemClockSleepIsAnExternalWaitThatCancellationEnds() async {
        // Arrange
        let activity = Activity.tracked()
        let opened = OpenedClock(TimeSource.system.continuous, activity: activity)
        let sleeper = activity.throwingRoot("sleeper") { try await opened.sleep(for: .seconds(3_600)) }
        await activity.quiescent()
        let waiting = activity.snapshot

        // Act
        sleeper.cancel()
        let outcome = await sleeper.result

        // Assert
        #expect(waiting?.external == ["SystemSleep"])
        #expect(waiting?.busy == 0)
        #expect(throws: CancellationError.self) { try outcome.get() }
        #expect(activity.snapshot?.live == 0)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// The system clocks count nothing; a source made with an activity carries it to the clocks opened from it.
    @Test func systemSourceIsUntrackedAndAnInjectedActivityReachesOpenedClocks() async {
        // Arrange
        let activity = Activity.tracked()
        let clock = StepClock()
        let source = TimeSource(continuous: clock, suspending: clock, activity: activity)
        let opened = OpenedClock.continuous(of: source)
        let signal = WakeSignal()

        // Act
        let root = activity.root("loop") { await opened.wait(for: .seconds(1), or: signal, since: 0) }
        await activity.quiescent()
        let waiting = activity.snapshot
        signal.notify()
        _ = await root.value

        // Assert
        #expect(TimeSource.system.activity.snapshot == nil)
        #expect(waiting?.live == 3)
    }

    /// A jitter source returns its draws in order; `.none` is the full delay.
    @Test func jitterSourceReturnsItsDrawsInOrder() throws {
        // Arrange
        let draws = [try Jitter(0.5), try Jitter(0.25)]
        let index = TimeRecorder(0)
        let source = JitterSource {
            var drawn = Jitter.none
            index.update { position in
                drawn = draws[position % draws.count]
                position += 1
            }
            return drawn
        }

        // Act
        let first = source.next()
        let second = source.next()

        // Assert
        #expect(first == draws[0])
        #expect(second == draws[1])
        #expect(JitterSource.none.next() == Jitter.none)
    }

    /// A diagnostic duration reports milliseconds and prints them with three decimals.
    @Test func diagnosticDurationReportsMilliseconds() {
        // Arrange
        let measured = DiagnosticDuration(.microseconds(3_002_250))

        // Act
        let milliseconds = measured.milliseconds

        // Assert
        #expect(milliseconds == 3_002.25)
        #expect(measured.description == "3002.25 ms")
        #expect(measured.reported == .microseconds(3_002_250))
    }
}

/// A clock moved by hand whose sleeps are tracked waits, so a test steps it and awaits quiescence.
private final class StepClock: Clock, Sendable {
    /// The time since the clock started, the sleepers and the count of sleeps started.
    private let state = Mutex(StepState())

    /// The current reading.
    var now: StepInstant {
        StepInstant(offset: state.withLock { $0.now })
    }

    /// One nanosecond.
    var minimumResolution: Duration { .nanoseconds(1) }

    /// Sleepers waiting now.
    var sleeperCount: Int {
        state.withLock { $0.sleepers.count }
    }

    /// Sleeps that parked since the clock was made.
    var sleepsStarted: Int {
        state.withLock { $0.started }
    }

    /// Parks until the clock reaches `deadline`; throws `CancellationError` when the task is cancelled first.
    func sleep(until deadline: StepInstant, tolerance: Duration?) async throws {
        let ticket = state.withLock { state -> Int in
            state.nextTicket += 1
            return state.nextTicket
        }
        try await withTaskCancellationHandler {
            try await TrackedContinuation.wait { (resumer: TrackedResumer<Void, CancellationError>) in
                let outcome = state.withLock { state -> Result<Void, CancellationError>? in
                    if Task.isCancelled {
                        return .failure(CancellationError())
                    }
                    if state.now >= deadline.offset {
                        return .success(())
                    }
                    state.started += 1
                    state.sleepers[ticket] = StepSleeper(deadline: deadline.offset, resumer: resumer)
                    return nil
                }
                if let outcome {
                    resumer.resume(with: outcome)
                }
            }
        } onCancel: {
            let sleeper = state.withLock { $0.sleepers.removeValue(forKey: ticket) }
            sleeper?.resumer.resume(throwing: CancellationError())
        }
    }

    /// Moves the clock forward and wakes every sleeper whose deadline it reached.
    func advance(by duration: Duration) {
        let due = state.withLock { state -> [StepSleeper] in
            state.now += duration
            let reached = state.sleepers.filter { $0.value.deadline <= state.now }
            reached.keys.forEach { state.sleepers.removeValue(forKey: $0) }
            return Array(reached.values)
        }
        due.forEach { $0.resumer.resume(returning: ()) }
    }
}

/// A `StepClock` reading.
private struct StepInstant: InstantProtocol {
    /// The time since the clock started.
    let offset: Duration

    /// The reading `duration` later.
    func advanced(by duration: Duration) -> StepInstant {
        StepInstant(offset: offset + duration)
    }

    /// The duration to `other`.
    func duration(to other: StepInstant) -> Duration {
        other.offset - offset
    }

    /// Orders by offset.
    static func < (lhs: StepInstant, rhs: StepInstant) -> Bool { lhs.offset < rhs.offset }
}

/// A `StepClock`'s state.
private struct StepState {
    /// The time since the clock started.
    var now = Duration.zero
    /// Parked sleepers by ticket.
    var sleepers: [Int: StepSleeper] = [:]
    /// Sleeps that parked.
    var started = 0
    /// The last ticket handed out.
    var nextTicket = 0
}

/// One parked sleep.
private struct StepSleeper {
    /// When it ends.
    let deadline: Duration
    /// Ends it.
    let resumer: TrackedResumer<Void, CancellationError>
}
