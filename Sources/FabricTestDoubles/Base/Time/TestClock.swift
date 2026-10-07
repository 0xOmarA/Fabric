package import FabricCore
internal import Synchronization

/// A clock that moves only when a test says so, and wakes the sleepers whose deadline it passes.
///
/// `TimeSource` holds two clocks (backbone 3.7), so a test needs two of these that move independently:
/// `TestTimeSource` owns the pair. A sleeper parks until `advance(by:)` carries the clock to or past its
/// deadline, or until its task is cancelled; nothing here reads the system clocks, so a test that sleeps for
/// an hour finishes at once. Its readings are also `ContinuousClock` instants (the system instant when the clock was
/// made plus its offset), so receipts, commit contexts and attention facts of one test share one timeline.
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

    /// Parks until the clock reaches `deadline`; returns at once when it already has. Throws
    /// `CancellationError` when the task is cancelled first, which unparks the sleeper.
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
    /// duration moves nothing: a monotonic clock never runs backwards.
    package func advance(by duration: Duration) {
        let due = state.withLock { $0.advance(by: max(duration, .zero)) }
        due.forEach { $0.resume() }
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

    /// The number of parked sleepers.
    var sleeperCount: Int { sleepers.count }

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
        if cancelled {
            return .cancelled
        }
        if deadline <= now {
            return .resumeNow
        }
        sleepers[ticket] = Sleeper(deadline: deadline, continuation: continuation)
        return .parked
    }

    /// Removes a parked sleeper and returns its continuation, which is absent when it was already woken.
    mutating func unpark(_ ticket: Int) -> CheckedContinuation<Void, any Error>? {
        sleepers.removeValue(forKey: ticket)?.continuation
    }

    /// Moves forward and removes the sleepers now due, earliest deadline first.
    mutating func advance(by duration: Duration) -> [CheckedContinuation<Void, any Error>] {
        now += duration
        let due = sleepers.filter { $0.value.deadline <= now }.sorted { $0.value.deadline < $1.value.deadline }
        due.forEach { sleepers.removeValue(forKey: $0.key) }
        return due.map(\.value.continuation)
    }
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
