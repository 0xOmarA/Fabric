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
        /// The tests waiting for a number of sleepers.
        var countWaiters: [CountWaiter] = []
        /// How many sleeps parked since the clock was made.
        var parks = 0
        /// The tests waiting for a number of parked sleeps.
        var parkWaiters: [CountWaiter] = []

        /// Counts a parked sleep and takes the waits it completes: those for the new number of sleepers and those for
        /// at most the new number of parks.
        mutating func parked() -> [CheckedContinuation<Void, Never>] {
            parks += 1
            let total = parks
            let reached = parkWaiters.filter { $0.count <= total }
            parkWaiters.removeAll { $0.count <= total }
            return reached.map(\.continuation) + reachedCount()
        }

        /// Takes the waits for the current number of sleepers, which their caller resumes outside the lock.
        mutating func reachedCount() -> [CheckedContinuation<Void, Never>] {
            let count = sleepers.count
            let reached = countWaiters.filter { $0.count == count }
            countWaiters.removeAll { $0.count == count }
            return reached.map(\.continuation)
        }
    }

    /// A test waiting until exactly `count` tasks wait for their instant, or until `count` sleeps parked.
    private struct CountWaiter {
        /// The number it waits for.
        let count: Int
        /// How to wake it.
        let continuation: CheckedContinuation<Void, Never>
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
        /// It waits; the tests waiting for the new number of sleepers are released.
        case parked([CheckedContinuation<Void, Never>])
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
                    return .parked(state.parked())
                }
                switch arrival {
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .due: continuation.resume()
                case .parked(let released): released.forEach { $0.resume() }
                }
            }
        } onCancel: {
            let woken = state.withLock { state -> CancelledSleep? in
                if let sleeper = state.sleepers.removeValue(forKey: id) {
                    return CancelledSleep(sleeper: sleeper.continuation, released: state.reachedCount())
                }
                state.cancelledEarly.insert(id)
                return nil
            }
            woken?.sleeper.resume(throwing: CancellationError())
            woken?.released.forEach { $0.resume() }
        }
    }

    /// Returns once exactly `count` tasks wait for their instant, so a test moves the timeline only after the code
    /// under test parked its sleeps or dropped them (an event, never a poll).
    func sleepers(_ count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let reached = state.withLock { state -> Bool in
                guard state.sleepers.count != count else {
                    return true
                }
                state.countWaiters.append(CountWaiter(count: count, continuation: continuation))
                return false
            }
            if reached {
                continuation.resume()
            }
        }
    }

    /// Returns once `total` sleeps have parked since the clock was made, so a test that knows the order in which the
    /// code under test sleeps reads `pendingDelays` right after a given sleep parked, even when a shorter-lived sleep
    /// parked and was dropped before it.
    func parks(_ total: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let reached = state.withLock { state -> Bool in
                guard state.parks < total else {
                    return true
                }
                state.parkWaiters.append(CountWaiter(count: total, continuation: continuation))
                return false
            }
            if reached {
                continuation.resume()
            }
        }
    }

    /// Moves the timeline forward and wakes every sleeper whose instant has come.
    func advance(by duration: Duration) {
        let woken = state.withLock { state -> AdvanceWake in
            state.now += duration
            let ready = state.sleepers.filter { $0.value.deadline <= state.now }
            for id in ready.keys {
                state.sleepers[id] = nil
            }
            return AdvanceWake(due: ready.values.map(\.continuation), released: ready.isEmpty ? [] : state.reachedCount())
        }
        for continuation in woken.due {
            continuation.resume()
        }
        woken.released.forEach { $0.resume() }
    }

    /// A sleep cancelled while parked and the tests waiting for the number of sleepers it left.
    private struct CancelledSleep {
        /// The cancelled sleeper.
        let sleeper: CheckedContinuation<Void, any Error>
        /// The released count waits.
        let released: [CheckedContinuation<Void, Never>]
    }

    /// The sleepers an advance woke and the tests waiting for the number of sleepers it left.
    private struct AdvanceWake {
        /// The woken sleepers.
        let due: [CheckedContinuation<Void, any Error>]
        /// The released count waits.
        let released: [CheckedContinuation<Void, Never>]
    }
}
