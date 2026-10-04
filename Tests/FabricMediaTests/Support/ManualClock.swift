import FabricCore
import Synchronization

/// A clock that moves only when a test says so, for the media repository's linger delay, retry instants and
/// attempt budget. (FabricMediaTests links FabricMedia only, so it carries its own copy of the test clock
/// idea of FabricTestDoubles.)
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
                    return .parked
                }
                switch arrival {
                case .now: continuation.resume()
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .parked: break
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

    /// Moves the clock in steps, letting the tasks woken at each step run before the next.
    func advance(by duration: Duration, step: Duration) async {
        var moved = Duration.zero
        while moved < duration {
            let next = min(step, duration - moved)
            advance(by: next)
            moved += next
            await settle()
        }
    }

    /// Waits until at least `count` tasks sleep on the clock, giving up after a bounded number of turns.
    func waitForSleepers(atLeast count: Int) async {
        for _ in 0..<100_000 where sleeperCount < count {
            await Task.yield()
        }
    }

    /// Waits until a sleeper is parked with a deadline at most `horizon` from now, giving up after a bounded
    /// number of turns: a delay the code under test measures from `now` must be parked before the test moves
    /// the clock, or it is measured from the moved clock and never comes due.
    func waitForSleeper(dueWithin horizon: Duration) async {
        for _ in 0..<100_000 where !hasSleeper(dueWithin: horizon) {
            await Task.yield()
        }
    }

    /// Whether a sleeper is parked with a deadline at most `horizon` from now.
    private func hasSleeper(dueWithin horizon: Duration) -> Bool {
        state.withLock { state in state.sleepers.values.contains { $0.deadline <= state.now + horizon } }
    }

    /// The clocks a repository takes; both move together because these tests never model sleep.
    var timeSource: TimeSource {
        TimeSource(continuous: self, suspending: self)
    }
}

/// Lets other tasks run for a while, so work woken by a clock or a transport event reaches its next wait.
func settle(turns: Int = 200) async {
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
    /// Waits.
    case parked
}
