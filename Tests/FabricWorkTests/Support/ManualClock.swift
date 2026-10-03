import Synchronization

/// A `Clock<Duration>` that moves only when a test advances it, so retry delays, observation deadlines and the
/// once-per-minute attempt reset are driven exactly (backbone 3.7: every clock is injected).
final class ManualClock: Clock, Sendable {
    /// A point on the manual clock: the duration since it started.
    struct Instant: InstantProtocol {
        /// The offset from the clock's start.
        let offset: Duration

        /// The instant `duration` later.
        func advanced(by duration: Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        /// The duration to `other`.
        func duration(to other: Instant) -> Duration {
            other.offset - offset
        }

        /// Orders by offset.
        static func < (lhs: Instant, rhs: Instant) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    /// The time and the sleepers.
    private let state = Mutex(ClockState())

    /// The current instant.
    var now: Instant {
        state.withLock { $0.now }
    }

    /// No resolution limit.
    var minimumResolution: Duration { .zero }

    /// The number of tasks sleeping on the clock.
    var sleeperCount: Int {
        state.withLock { $0.sleepers.count }
    }

    /// Sleeps until the clock reaches `deadline`; throws `CancellationError` when the task is cancelled.
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let ticket = state.withLock { state -> Int in
            state.nextTicket += 1
            return state.nextTicket
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let verdict = state.withLock { state -> SleepVerdict in
                    if state.cancelled.remove(ticket) != nil {
                        return .cancelled
                    }
                    if deadline <= state.now {
                        return .due
                    }
                    state.sleepers.append(Sleeper(ticket: ticket, deadline: deadline, continuation: continuation))
                    return .waiting
                }
                switch verdict {
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .due: continuation.resume()
                case .waiting: break
                }
            }
        } onCancel: {
            let sleeper = state.withLock { state -> Sleeper? in
                guard let index = state.sleepers.firstIndex(where: { $0.ticket == ticket }) else {
                    state.cancelled.insert(ticket)
                    return nil
                }
                return state.sleepers.remove(at: index)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves the clock forward and wakes every sleeper whose deadline passed.
    func advance(by duration: Duration) {
        let due = state.withLock { state -> [Sleeper] in
            state.now = state.now.advanced(by: duration)
            let now = state.now
            let due = state.sleepers.filter { $0.deadline <= now }
            state.sleepers.removeAll { $0.deadline <= now }
            return due
        }
        due.forEach { $0.continuation.resume() }
    }
}

/// The mutable state of a manual clock.
private struct ClockState {
    /// The current instant.
    var now = ManualClock.Instant(offset: .zero)
    /// The waiting sleepers.
    var sleepers: [Sleeper] = []
    /// Tickets cancelled before they registered.
    var cancelled: Set<Int> = []
    /// The last ticket handed out.
    var nextTicket = 0
}

/// One sleeping task.
private struct Sleeper {
    /// Its ticket.
    let ticket: Int
    /// When it wakes.
    let deadline: ManualClock.Instant
    /// Its continuation.
    let continuation: CheckedContinuation<Void, any Error>
}

/// What a new sleeper found.
private enum SleepVerdict {
    /// The task was already cancelled.
    case cancelled
    /// The deadline has passed.
    case due
    /// It waits.
    case waiting
}
