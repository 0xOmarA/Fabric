internal import FabricCore
internal import FabricRuntime
internal import Synchronization

/// One of the host's two clocks (backbone 3.7): a system clock running at the timing's rate, plus every jump the test
/// asked for with `advanceClock`.
///
/// Production timing runs at real speed, so the runtime behaves as in the app and the agent, and a test can still
/// skip ahead (an hour of awake time for an idle soak, ten minutes for a stall threshold) without waiting. Accelerated
/// timing runs a thousand times faster (PN-S28c: the 5-minute safety pass every 300 ms of real time). A sleeper wakes
/// when the clock reaches its deadline, whichever way it got there.
///
/// ```swift
/// let clock = HostClock(base: SuspendingClock(), rate: 1)
/// clock.advance(by: .seconds(600))          // a jump: every sleeper due by then wakes
/// ```
///
/// Its readings are also `ContinuousClock` instants (the system instant when the clock started plus its offset), so the
/// receipts, commit contexts and attention facts of a host move with `advanceClock` and `sleepMachine` (CR-W6-4).
final class HostClock: ContinuousInstantClock, Sendable {
    /// A point on the clock, as the distance from where it started.
    struct Instant: InstantProtocol, Hashable, Sendable {
        /// Time since the clock was created.
        let offset: Duration

        /// The instant `duration` later.
        func advanced(by duration: Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        /// The duration from `self` to `other`.
        func duration(to other: Instant) -> Duration {
            other.offset - offset
        }

        /// Orders by offset.
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    /// The system instant the clock's start stands for.
    private let anchor = ContinuousClock.now
    /// The system clock's elapsed time since this clock started.
    private let elapsed: @Sendable () -> Duration
    /// Sleeps on the system clock.
    private let realSleep: @Sendable (Duration) async throws -> Void
    /// Clock time per unit of real time.
    private let rate: Int64
    /// The jumps so far.
    private let jumps = Mutex(Duration.zero)
    /// Woken at every jump, so sleepers re-check their deadline.
    private let jumped = WakeSignal()

    /// A clock over `base` running `rate` times faster.
    init<Base: Clock<Duration>>(base: Base, rate: Int64) {
        let start = base.now
        elapsed = { start.duration(to: base.now) }
        realSleep = { duration in try await base.sleep(for: duration) }
        self.rate = max(rate, 1)
    }

    /// The current instant.
    var now: Instant {
        Instant(offset: elapsed() * rate + jumps.withLock { $0 })
    }

    /// The current instant as a `ContinuousClock` instant: the anchor moved by the clock's offset.
    var continuousInstant: ContinuousClock.Instant {
        anchor.advanced(by: now.offset)
    }

    /// The system clocks resolve nanoseconds.
    var minimumResolution: Duration { .nanoseconds(1) }

    /// Jumps forward by `duration` and wakes every sleeper, which wakes for good when its deadline has passed. A
    /// negative duration moves nothing: the clocks are monotonic.
    func advance(by duration: Duration) {
        jumps.withLock { $0 += max(duration, .zero) }
        jumped.notify()
    }

    /// Parks until the clock reaches `deadline`; throws `CancellationError` when the task is cancelled first.
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        while true {
            try Task.checkCancellation()
            let generation = jumped.generation
            let remaining = now.duration(to: deadline)
            guard remaining > .zero else {
                return
            }
            let realWait = remaining / rate + .nanoseconds(1)
            let realSleep = realSleep
            let jumped = jumped
            await withTaskGroup(of: Void.self) { group in
                group.addTask { try? await realSleep(realWait) }
                group.addTask { await jumped.wait(since: generation) }
                await group.next()
                group.cancelAll()
            }
        }
    }
}

/// The host's clocks: the continuous one counts simulated machine sleep, the suspending one does not.
struct HostTime: Sendable {
    /// Deadlines, backoff, observation windows.
    let continuous: HostClock
    /// Awake-time measurements: the watchdog, yield escalation, the safety pass.
    let suspending: HostClock

    /// Clocks over the system's at `timing`'s rate.
    init(timing: HostTiming) {
        continuous = HostClock(base: ContinuousClock(), rate: timing.rate)
        suspending = HostClock(base: SuspendingClock(), rate: timing.rate)
    }

    /// The clocks in the shape components take them.
    var source: TimeSource {
        TimeSource(continuous: continuous, suspending: suspending, activity: .untracked)
    }

    /// Time the machine spent running: both clocks jump.
    func advanceAwake(by duration: Duration) {
        continuous.advance(by: duration)
        suspending.advance(by: duration)
    }

    /// Time the machine spent asleep: only the continuous clock jumps.
    func sleepMachine(for duration: Duration) {
        continuous.advance(by: duration)
    }
}
