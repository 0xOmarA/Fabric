import Synchronization

/// A clock the test advances by hand, so a deadline passes exactly when the test says and never because time went by.
final class ManualTestClock: Clock, Sendable {
    /// A point on the manual timeline.
    struct Instant: InstantProtocol {
        /// The distance from the start of the timeline.
        var offset: Duration

        /// The instant `duration` later.
        func advanced(by duration: Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        /// The duration from this instant to `other`.
        func duration(to other: Instant) -> Duration {
            other.offset - offset
        }

        /// Orders instants by their offset.
        static func < (lhs: Instant, rhs: Instant) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    /// What the clock keeps.
    private struct State {
        /// The position of the timeline.
        var now = Duration.zero
        /// The last sleeper number handed out.
        var lastID = 0
        /// The sleepers waiting for their instant.
        var sleepers: [Int: Sleeper] = [:]
        /// Sleepers cancelled before they parked.
        var cancelledEarly: Set<Int> = []
    }

    /// A parked sleeper.
    private struct Sleeper {
        /// When it wakes.
        let deadline: Duration
        /// How to wake it.
        let continuation: CheckedContinuation<Void, any Error>
    }

    /// What a sleeper arriving finds.
    private enum Arrival {
        /// Cancelled first.
        case cancelled
        /// Its instant already passed.
        case due
        /// It waits.
        case parked
    }

    /// The timeline.
    private let state = Mutex(State())

    /// The start of the timeline.
    var now: Instant {
        Instant(offset: state.withLock { $0.now })
    }

    /// The finest step of the timeline.
    var minimumResolution: Duration {
        .nanoseconds(1)
    }

    /// How many tasks wait for their instant.
    var sleeperCount: Int {
        state.withLock { $0.sleepers.count }
    }

    /// How far each waiting task's instant lies ahead, shortest first, so a test can tell a deadline from a delay
    /// before it advances the timeline.
    var pendingDelays: [Duration] {
        state.withLock { state in state.sleepers.values.map { $0.deadline - state.now }.sorted() }
    }

    /// Waits until the test advances the timeline to `deadline`, or the task is cancelled.
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = state.withLock { state -> Int in
            state.lastID += 1
            return state.lastID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let arrival = state.withLock { state -> Arrival in
                    if state.cancelledEarly.remove(id) != nil {
                        return .cancelled
                    }
                    if deadline.offset <= state.now {
                        return .due
                    }
                    state.sleepers[id] = Sleeper(deadline: deadline.offset, continuation: continuation)
                    return .parked
                }
                switch arrival {
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .due: continuation.resume()
                case .parked: break
                }
            }
        } onCancel: {
            let parked = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                if let sleeper = state.sleepers.removeValue(forKey: id) {
                    return sleeper.continuation
                }
                state.cancelledEarly.insert(id)
                return nil
            }
            parked?.resume(throwing: CancellationError())
        }
    }

    /// Moves the timeline forward and wakes every sleeper whose instant has come.
    func advance(by duration: Duration) {
        let due = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            state.now += duration
            let ready = state.sleepers.filter { $0.value.deadline <= state.now }
            for id in ready.keys {
                state.sleepers[id] = nil
            }
            return ready.values.map(\.continuation)
        }
        for continuation in due {
            continuation.resume()
        }
    }
}
