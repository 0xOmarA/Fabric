import FabricCore
import Synchronization

/// A clock that moves only when a test says so, for the custodian's Keychain deadlines. (FabricAccountTests
/// links FabricAccount only, so it carries its own copy of FabricTestDoubles' test clock idea.)
final class ManualClock: Clock, Sendable {
    /// A point on the clock.
    struct Instant: InstantProtocol, Hashable, Sendable {
        /// Time since the clock started.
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
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    /// The position and the sleepers.
    private let state = Mutex(ManualClockState())

    /// The current instant.
    var now: Instant {
        state.withLock { Instant(offset: $0.now) }
    }

    /// One nanosecond.
    var minimumResolution: Duration { .nanoseconds(1) }

    /// Sleepers parked now.
    var sleeperCount: Int {
        state.withLock { $0.sleepers.count }
    }

    /// The clocks a custodian takes; both move together because these tests never model machine sleep.
    var timeSource: TimeSource {
        TimeSource(continuous: self, suspending: self)
    }

    /// Parks until the clock reaches `deadline` or the task is cancelled.
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let ticket = state.withLock { state -> Int in
            state.nextTicket += 1
            return state.nextTicket
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let arrival = state.withLock { state -> Arrival in
                    if Task.isCancelled || state.cancelled.remove(ticket) != nil {
                        return .cancelled
                    }
                    if deadline.offset <= state.now {
                        return .now
                    }
                    state.sleepers[ticket] = ManualSleeper(deadline: deadline.offset, continuation: continuation)
                    return .parked(state.sleeperWaiters.takeReached(state.sleepers.count))
                }
                switch arrival {
                case .now: continuation.resume()
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .parked(let reached): reached.forEach { $0.resume() }
                }
            }
        } onCancel: {
            let sleeper = state.withLock { state -> ManualSleeper? in
                guard let sleeper = state.sleepers.removeValue(forKey: ticket) else {
                    state.cancelled.insert(ticket)
                    return nil
                }
                return sleeper
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves the clock forward and wakes the sleepers it passes.
    func advance(by duration: Duration) {
        let due = state.withLock { state -> [ManualSleeper] in
            state.now += duration
            let due = state.sleepers.filter { $0.value.deadline <= state.now }
            due.keys.forEach { state.sleepers.removeValue(forKey: $0) }
            return due.values.sorted { $0.deadline < $1.deadline }
        }
        due.forEach { $0.continuation.resume() }
    }

    /// Returns once at least `count` tasks sleep on the clock (or the waiting task is cancelled). The caller parks
    /// until the sleeper that makes `count` resumes it, however long a busy machine takes, so a test never moves
    /// time before the code under test went to sleep; code that never sleeps runs the test into its time limit.
    func waitForSleepers(atLeast count: Int) async {
        let ticket = state.withLock { $0.sleeperWaiters.nextTicket() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let now = state.withLock { state in
                    state.sleeperWaiters.park(continuation, ticket: ticket, target: count, current: state.sleepers.count)
                }
                now?.resume()
            }
        } onCancel: {
            state.withLock { $0.sleeperWaiters.cancel(ticket) }?.resume()
        }
    }
}

/// Lets other tasks run for a while, so work that is free to proceed reaches its next wait.
func settle(turns: Int = 1_000) async {
    for _ in 0..<turns {
        await Task.yield()
    }
}

/// The state of a manual clock.
private struct ManualClockState {
    /// The position.
    var now: Duration = .zero
    /// The last ticket.
    var nextTicket = 0
    /// Parked sleepers.
    var sleepers: [Int: ManualSleeper] = [:]
    /// Tickets cancelled before they parked.
    var cancelled: Set<Int> = []
    /// `waitForSleepers` callers parked until enough tasks sleep.
    var sleeperWaiters = CountWaiters()
}

/// A parked sleeper.
private struct ManualSleeper {
    /// When it wakes.
    let deadline: Duration
    /// How to wake it.
    let continuation: CheckedContinuation<Void, any Error>
}

/// What a sleeper arriving does.
private enum Arrival {
    /// The deadline passed.
    case now
    /// Cancelled first.
    case cancelled
    /// Waits; these `waitForSleepers` callers saw enough sleepers with it and are resumed after the lock.
    case parked([CheckedContinuation<Void, Never>])
}
