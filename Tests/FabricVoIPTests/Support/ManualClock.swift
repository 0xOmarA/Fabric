import Synchronization

/// A clock that moves only when a test advances it; sleepers wake when it passes their deadline or when their
/// task is cancelled.
final class ManualClock: Clock, Sendable {
    /// A point on the clock: the distance from where it started.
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

    /// The position and the parked sleepers.
    private let state = Mutex(ClockState())

    /// The current instant.
    var now: Instant { state.withLock { $0.now } }

    /// No resolution limit.
    var minimumResolution: Duration { .zero }

    /// Parks until the clock reaches `deadline` or the task is cancelled.
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let key = state.withLock { state in
            state.nextKey += 1
            return state.nextKey
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let outcome = state.withLock { state -> SleepStart in
                    if state.cancelled.remove(key) != nil {
                        return .cancelled
                    }
                    if deadline <= state.now {
                        return .due
                    }
                    state.sleepers[key] = Sleeper(deadline: deadline, continuation: continuation)
                    return .parked
                }
                switch outcome {
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .due: continuation.resume()
                case .parked: break
                }
            }
        } onCancel: {
            let sleeper = state.withLock { state -> Sleeper? in
                guard let sleeper = state.sleepers.removeValue(forKey: key) else {
                    state.cancelled.insert(key)
                    return nil
                }
                return sleeper
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves the clock forward and wakes every sleeper whose deadline it passed.
    func advance(by duration: Duration) {
        let woken = state.withLock { state -> [Sleeper] in
            state.now = state.now.advanced(by: duration)
            let now = state.now
            let due = state.sleepers.filter { $0.value.deadline <= now }
            due.keys.forEach { state.sleepers[$0] = nil }
            return Array(due.values)
        }
        woken.forEach { $0.continuation.resume() }
    }
}

/// The clock's mutable state.
private struct ClockState: Sendable {
    /// The current instant.
    var now = ManualClock.Instant(offset: .zero)
    /// Parked sleepers by key.
    var sleepers: [Int: Sleeper] = [:]
    /// Keys whose task was cancelled before it parked.
    var cancelled: Set<Int> = []
    /// The last key handed out.
    var nextKey = 0
}

/// One parked sleeper.
private struct Sleeper: Sendable {
    /// When it wakes.
    let deadline: ManualClock.Instant
    /// How it is woken.
    let continuation: CheckedContinuation<Void, any Error>
}

/// How a sleep began.
private enum SleepStart {
    /// The task was already cancelled.
    case cancelled
    /// The deadline had passed.
    case due
    /// It waits.
    case parked
}

/// A deterministic generator for the random sequence tests (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    /// The state.
    private var state: UInt64

    /// A generator from `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next value.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
