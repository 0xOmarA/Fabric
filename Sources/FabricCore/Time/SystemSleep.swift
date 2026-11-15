internal import Foundation
internal import Synchronization

/// A sleep on the system's continuous clock whose cancellation releases everything it holds at once (BB CR-W13-3).
///
/// `ContinuousClock.sleep` schedules a job of its own that stays scheduled until the original deadline when the
/// sleeping task is cancelled, and that job keeps a task, its allocator slab and a dispatch timer alive until then. The
/// coordinator watches the first-byte and idle deadlines of every exchange (up to 15 minutes) and ends the watch when
/// the exchange completes, so each completed request left about 1.5 KB behind for the rest of its deadline. With a long
/// poll every 30 s that is a handful; under a burst of short requests it is one per request: W13.1's accelerated idle
/// soak (PN-S28c), whose sync loop is restarted about ten times a second, kept about 2,000 of them alive, and the
/// footprint rose and fell by megabytes with the request rate. This sleep is a dispatch timer that the cancellation
/// cancels, so a cancelled sleep holds nothing.
///
/// The sleep is an external wait (backbone 3.7, CR-W13-19): real time is outside the tracked tasks, so a tracked sleeper
/// is idle and listed under the activity snapshot's `external` as `SystemSleep` until the timer fires or the task is
/// cancelled, which counts it busy again before resuming it. Moved from FabricNet/Clock to FabricCore so every
/// `OpenedClock` on the system clock sleeps this way.
///
/// ```swift
/// try await SystemSleep.sleep(until: ContinuousClock.now.advanced(by: .seconds(150)))
/// try await SystemSleep.sleep(until: ContinuousClock.now.advanced(by: .seconds(30)), leeway: .upTo(.seconds(10)))
/// ```
package enum SystemSleep {
    /// The queue every timer fires on; a firing only resumes a continuation.
    private static let queue = DispatchQueue(label: "app.fabric.core.sleep")
    /// Timers armed and not yet fired or cancelled, so tests can see that a cancellation released its timer.
    private static let armed = Mutex(0)

    /// Returns at `deadline`, at once when it has passed; throws `CancellationError` as soon as the task is cancelled.
    package static func sleep(until deadline: ContinuousClock.Instant, leeway: SleepLeeway = .exact) async throws(CancellationError) {
        try await sleep(until: deadline, leeway: leeway, timers: .processOnly)
    }

    /// Returns at `deadline` like `sleep(until:)`, and counts the timer it arms in `timers` too, from arming until it
    /// fires or is cancelled (backbone 6.4, CR-W13-70): the census-scoped count of `OpenedClock.counted(in:)`, which a
    /// test reads as a delta over its own composition while `armedTimers` stays the process-wide figure.
    package static func sleep(
        until deadline: ContinuousClock.Instant, leeway: SleepLeeway = .exact, countingIn timers: LiveCounter
    ) async throws(CancellationError) {
        try await sleep(until: deadline, leeway: leeway, timers: .alsoIn(timers))
    }

    /// The sleep, counting its timer process-wide and in `timers`.
    private static func sleep(until deadline: ContinuousClock.Instant, leeway: SleepLeeway, timers: TimerCounting) async throws(CancellationError) {
        guard !Task.isCancelled else {
            throw CancellationError()
        }
        guard ContinuousClock.now < deadline else {
            return
        }
        let timer = SleepTimer(deadline: deadline, leeway: leeway, token: ParkToken.current, counting: timers)
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    timer.arm(continuation)
                }
            } onCancel: {
                timer.cancel()
            }
        } catch {
            throw CancellationError()
        }
    }

    /// Timers armed now (diagnostics and tests).
    package static var armedTimers: Int {
        armed.withLock { $0 }
    }

    /// Counts a timer armed or released.
    fileprivate static func count(_ change: Int) {
        armed.withLock { $0 += change }
    }

    /// The queue timers fire on.
    fileprivate static var timerQueue: DispatchQueue {
        queue
    }
}

/// One sleep's timer: armed with its continuation, then fired or cancelled exactly once.
private final class SleepTimer: Sendable {
    /// The instant the sleep ends.
    private let deadline: ContinuousClock.Instant
    /// How late the timer may fire.
    private let leeway: SleepLeeway
    /// The sleeping task's tracked slot.
    private let token: ParkToken?
    /// Where the sleep stands.
    private let state = Mutex(SleepTimerState.notArmed)
    /// Where the armed timer is counted besides the process-wide count.
    private let counting: TimerCounting

    /// A timer for `deadline` of the task `token` counts, not armed yet, counted in `counting` while armed.
    init(deadline: ContinuousClock.Instant, leeway: SleepLeeway, token: ParkToken?, counting: TimerCounting) {
        self.deadline = deadline
        self.leeway = leeway
        self.token = token
        self.counting = counting
    }

    /// Starts the timer for `continuation`, or ends the sleep at once when the cancellation came first. The source is
    /// made and activated under the lock, so no path ever cancels or releases an inactive source, which libdispatch
    /// refuses. The timer is counted before the task parks: parking can end its activity's quiescence wait at once, and
    /// a waiter that reads the counts then must find the timer counted (as `finish` counts the release before it
    /// resumes the sleeper).
    func arm(_ continuation: CheckedContinuation<Void, any Error>) {
        let armed = state.withLock { state -> Bool in
            guard case .notArmed = state else {
                return false
            }
            let source = DispatchSource.makeTimerSource(queue: SystemSleep.timerQueue)
            source.setEventHandler { [weak self] in self?.fire() }
            source.schedule(wallDeadline: .now() + Self.dispatchInterval(ContinuousClock.now.duration(to: deadline)), leeway: dispatchLeeway)
            source.activate()
            state = .armed(continuation, source)
            SystemSleep.count(1)
            counting.armed()
            token?.park(external: "SystemSleep")
            return true
        }
        if !armed {
            continuation.resume(throwing: CancellationError())
        }
    }

    /// The timer fired: ends the sleep when the deadline has passed on the continuous clock, else waits the rest (the
    /// wall clock the timer runs on can be set back).
    private func fire() {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining <= .zero else {
            state.withLock { state in
                if case .armed(_, let source) = state {
                    source.schedule(wallDeadline: .now() + Self.dispatchInterval(remaining), leeway: dispatchLeeway)
                }
            }
            return
        }
        finish(with: .success(()))
    }

    /// The task was cancelled: ends the sleep with `CancellationError` and releases the timer.
    func cancel() {
        let pending = state.withLock { state -> Bool in
            guard case .notArmed = state else {
                return true
            }
            state = .ended
            return false
        }
        if pending {
            finish(with: .failure(CancellationError()))
        }
    }

    /// Resumes the continuation once and cancels the timer.
    private func finish(with result: Result<Void, CancellationError>) {
        let ended = state.withLock { [token] state -> SleepTimerState in
            let previous = state
            state = .ended
            if case .armed = previous {
                token?.unpark()
            }
            return previous
        }
        guard case .armed(let continuation, let source) = ended else {
            return
        }
        source.cancel()
        SystemSleep.count(-1)
        counting.released()
        continuation.resume(with: result.mapError { $0 as any Error })
    }

    /// The leeway the dispatch timer is given: the system's default for an exact sleep.
    private var dispatchLeeway: DispatchTimeInterval {
        switch leeway {
        case .exact: .nanoseconds(0)
        case .upTo(let leeway): Self.dispatchInterval(leeway)
        }
    }

    /// `duration` as a dispatch interval, whole nanoseconds, at least one.
    private static func dispatchInterval(_ duration: Duration) -> DispatchTimeInterval {
        let nanoseconds = duration.components.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        guard !nanoseconds.overflow else {
            return .never
        }
        let total = nanoseconds.partialValue.addingReportingOverflow(duration.components.attoseconds / 1_000_000_000)
        guard !total.overflow else {
            return .never
        }
        return .nanoseconds(Int(clamping: max(total.partialValue, 1)))
    }
}

/// Where an armed timer is counted besides `SystemSleep.armedTimers` (backbone 6.4).
private enum TimerCounting: Sendable {
    /// Only in the process-wide count: a sleep no census asked to count.
    case processOnly
    /// In this census counter too.
    case alsoIn(LiveCounter)

    /// The timer was armed.
    func armed() {
        if case .alsoIn(let counter) = self {
            counter.opened()
        }
    }

    /// The timer fired or was cancelled.
    func released() {
        if case .alsoIn(let counter) = self {
            counter.closed()
        }
    }
}

/// Where one sleep's timer stands.
private enum SleepTimerState {
    /// Made, not armed yet: a cancellation now ends the sleep as soon as it is armed.
    case notArmed
    /// Waiting for the deadline.
    case armed(CheckedContinuation<Void, any Error>, any DispatchSourceTimer)
    /// Fired or cancelled.
    case ended
}
