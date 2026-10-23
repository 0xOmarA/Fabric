package import FabricCore
internal import Synchronization

/// A clock that moves only when a test says so, and wakes the sleepers whose deadline it passes.
///
/// `TimeSource` holds two clocks (backbone 3.7), so a test needs two of these that move independently:
/// `TestTimeSource` owns the pair. A sleeper parks until `advance(by:)` carries the clock to or past its
/// deadline, or until its task is cancelled; nothing here reads the system clocks, so a test that sleeps for
/// an hour finishes at once. Its readings are also `ContinuousClock` instants (the system instant when the clock was
/// made plus its offset), so receipts, commit contexts and attention facts of one test share one timeline.
///
/// `holdWakeups()` models a timer that fires late or a task the scheduler resumes late: until `releaseWakeups()`, a
/// sleeper whose deadline passes, or whose task is cancelled, stays parked, so a test reads the state of the code
/// under test in the moment after its deadline or its cancellation and before it runs on. Without it that moment is
/// a race the test cannot win on purpose (a reconciler parked with its timed pass already due).
package final class TestClock: ContinuousInstantClock, Sendable {
    /// A point on the clock, as the distance from where the clock started.
    package struct Instant: InstantProtocol, Hashable, Sendable {
        /// Time since the clock was created.
        package let offset: Duration

        /// The instant `offset` after the clock started.
        package init(offset: Duration) {
            self.offset = offset
        }

        /// The instant `duration` later.
        package func advanced(by duration: Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        /// The duration from `self` to `other`.
        package func duration(to other: Instant) -> Duration {
            other.offset - offset
        }

        /// Orders by offset.
        package static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    /// The clock's position and its parked sleepers.
    private let state = Mutex(TestClockState())
    /// The system instant the clock's start stands for.
    private let anchor = ContinuousClock.now

    /// A clock at its starting instant with no sleepers.
    package init() {}

    /// The current instant.
    package var now: Instant {
        state.withLock { Instant(offset: $0.now) }
    }

    /// The current instant as a `ContinuousClock` instant: the anchor moved by the clock's offset.
    package var continuousInstant: ContinuousClock.Instant {
        anchor.advanced(by: now.offset)
    }

    /// Tests do not model timer coalescing, so the resolution is one nanosecond.
    package var minimumResolution: Duration { .nanoseconds(1) }

    /// The number of tasks parked in `sleep`.
    package var sleeperCount: Int {
        state.withLock { $0.sleeperCount }
    }

    /// The number of wakeups a hold keeps (`holdWakeups()`).
    package var heldWakeupCount: Int {
        state.withLock { $0.heldWakeupCount }
    }

    /// Parks until the clock reaches `deadline`; returns at once when it already has. Throws
    /// `CancellationError` when the task is cancelled first, which unparks the sleeper. While wakeups are held, a
    /// sleeper that would return or throw at once waits for `releaseWakeups()` instead.
    package func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let ticket = state.withLock { $0.issueTicket() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let arrival = state.withLock { state in
                    state.park(continuation, until: deadline.offset, as: ticket, cancelled: Task.isCancelled)
                }
                switch arrival {
                case .resumeNow: continuation.resume()
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .parked: break
                }
            }
        } onCancel: {
            state.withLock { $0.unpark(ticket) }?.resume(throwing: CancellationError())
        }
    }

    /// Moves the clock forward and wakes every sleeper whose deadline it reaches, earliest first. A negative
    /// duration moves nothing: a monotonic clock never runs backwards. While wakeups are held, the clock moves and
    /// the sleepers it makes due wait for `releaseWakeups()`.
    package func advance(by duration: Duration) {
        let due = state.withLock { $0.advance(by: max(duration, .zero)) }
        due.forEach { $0.resume() }
    }

    /// Holds every wakeup from now on, by deadline or by cancellation, until `releaseWakeups()`: the sleepers stay
    /// parked though the clock moves past them or their tasks are cancelled, as a late timer or a late scheduler leaves them.
    package func holdWakeups() {
        state.withLock { $0.holdWakeups() }
    }

    /// Ends a hold: the sleepers it kept wake in the order they became due (a cancelled one throws
    /// `CancellationError`), and later wakeups are delivered at once again.
    package func releaseWakeups() {
        let held = state.withLock { $0.releaseWakeups() }
        for wakeup in held {
            switch wakeup.cause {
            case .deadline: wakeup.continuation.resume()
            case .cancellation: wakeup.continuation.resume(throwing: CancellationError())
            }
        }
    }
}

/// The mutable part of a `TestClock`, guarded by its lock.
private struct TestClockState {
    /// The clock's position.
    private(set) var now: Duration = .zero
    /// The next ticket number.
    private var nextTicket = 0
    /// Parked sleepers by ticket.
    private var sleepers: [Int: Sleeper] = [:]
    /// Whether wakeups are delivered at once or kept for `releaseWakeups()`.
    private var delivery = WakeupDelivery.immediate

    /// The number of parked sleepers.
    var sleeperCount: Int { sleepers.count }

    /// The number of wakeups held.
    var heldWakeupCount: Int {
        switch delivery {
        case .immediate: 0
        case .held(let held): held.count
        }
    }

    /// A fresh ticket naming one call of `sleep`.
    mutating func issueTicket() -> Int {
        defer { nextTicket += 1 }
        return nextTicket
    }

    /// Decides what a sleeper arriving now does, parking it when it must wait.
    mutating func park(
        _ continuation: CheckedContinuation<Void, any Error>, until deadline: Duration, as ticket: Int,
        cancelled: Bool
    ) -> SleeperArrival {
        let cause: WakeupCause
        if cancelled {
            cause = .cancellation
        } else if deadline <= now {
            cause = .deadline
        } else {
            sleepers[ticket] = Sleeper(deadline: deadline, continuation: continuation)
            return .parked
        }
        switch delivery {
        case .immediate:
            switch cause {
            case .deadline: return .resumeNow
            case .cancellation: return .cancelled
            }
        case .held(let held):
            delivery = .held(held + [HeldWakeup(continuation: continuation, cause: cause)])
            return .parked
        }
    }

    /// Removes a parked sleeper and returns its continuation, which is absent when it was already woken or when
    /// wakeups are held (then it is kept, to throw on release).
    mutating func unpark(_ ticket: Int) -> CheckedContinuation<Void, any Error>? {
        guard let sleeper = sleepers.removeValue(forKey: ticket) else {
            return nil
        }
        switch delivery {
        case .immediate:
            return sleeper.continuation
        case .held(let held):
            delivery = .held(held + [HeldWakeup(continuation: sleeper.continuation, cause: .cancellation)])
            return nil
        }
    }

    /// Moves forward and removes the sleepers now due, earliest deadline first; while wakeups are held they are kept
    /// and none is returned.
    mutating func advance(by duration: Duration) -> [CheckedContinuation<Void, any Error>] {
        now += duration
        let due = sleepers.filter { $0.value.deadline <= now }.sorted { $0.value.deadline < $1.value.deadline }
        due.forEach { sleepers.removeValue(forKey: $0.key) }
        let continuations = due.map(\.value.continuation)
        switch delivery {
        case .immediate:
            return continuations
        case .held(let held):
            delivery = .held(held + continuations.map { HeldWakeup(continuation: $0, cause: .deadline) })
            return []
        }
    }

    /// Starts holding wakeups; a hold already in place keeps what it holds.
    mutating func holdWakeups() {
        guard case .immediate = delivery else {
            return
        }
        delivery = .held([])
    }

    /// Ends the hold and returns what it kept, oldest first.
    mutating func releaseWakeups() -> [HeldWakeup] {
        defer { delivery = .immediate }
        switch delivery {
        case .immediate: return []
        case .held(let held): return held
        }
    }
}

/// How a `TestClock` delivers its sleepers' wakeups.
private enum WakeupDelivery {
    /// As they happen.
    case immediate
    /// Kept, oldest first, until the test releases them.
    case held([HeldWakeup])
}

/// A wakeup a hold kept.
private struct HeldWakeup {
    /// The sleeper to resume.
    let continuation: CheckedContinuation<Void, any Error>
    /// Whether it returns or throws when released.
    let cause: WakeupCause
}

/// Why a sleeper wakes.
private enum WakeupCause {
    /// The clock reached its deadline: it returns.
    case deadline
    /// Its task was cancelled: it throws `CancellationError`.
    case cancellation
}

/// A task parked until a deadline.
private struct Sleeper {
    /// When it wakes.
    let deadline: Duration
    /// How to wake it.
    let continuation: CheckedContinuation<Void, any Error>
}

/// What a sleeper arriving at the clock does.
private enum SleeperArrival {
    /// Its deadline has passed.
    case resumeNow
    /// Its task was cancelled before it parked.
    case cancelled
    /// It waits for `advance`.
    case parked
}
