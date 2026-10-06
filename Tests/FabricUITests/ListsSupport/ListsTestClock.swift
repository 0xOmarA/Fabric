import FabricCore
import FabricRuntime
import Synchronization

/// A continuous clock the test steps by hand: `now()` reads the stepped instant, and a sleeper wakes exactly when the
/// test steps past its deadline, so dwell, idle and rate-limit times are driven deterministically.
final class SteppedClock: InstantClock {
    /// The current instant and the sleepers.
    private let state: Mutex<SteppedClockState>

    /// A clock at `start`.
    init(start: ContinuousClock.Instant = .now) {
        state = Mutex(SteppedClockState(now: start))
    }

    /// The stepped instant.
    func now() -> ContinuousClock.Instant {
        state.withLock { $0.now }
    }

    /// Suspends until the clock is stepped to `deadline` or later; throws when the task is cancelled.
    func sleep(until deadline: ContinuousClock.Instant) async throws {
        let number = state.withLock { state -> UInt64 in
            state.lastSleeper &+= 1
            return state.lastSleeper
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let ready = state.withLock { state -> Bool in
                    guard state.now < deadline else {
                        return true
                    }
                    state.sleepers[number] = SteppedSleeper(deadline: deadline, continuation: continuation)
                    return false
                }
                if ready {
                    continuation.resume()
                }
            }
        } onCancel: {
            let sleeper = state.withLock { $0.sleepers.removeValue(forKey: number) }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Steps the clock forward by `duration`, waking every sleeper whose deadline has passed.
    func advance(by duration: Duration) {
        let woken = state.withLock { state -> [SteppedSleeper] in
            state.now = state.now + duration
            let due = state.sleepers.filter { $0.value.deadline <= state.now }
            for key in due.keys {
                state.sleepers[key] = nil
            }
            return Array(due.values)
        }
        for sleeper in woken {
            sleeper.continuation.resume()
        }
    }
}

/// The stepped clock's state.
private struct SteppedClockState {
    /// The current instant.
    var now: ContinuousClock.Instant
    /// Sleepers by number.
    var sleepers: [UInt64: SteppedSleeper] = [:]
    /// The number of the last sleeper.
    var lastSleeper: UInt64 = 0
}

/// One sleeper.
private struct SteppedSleeper {
    /// When it wakes.
    let deadline: ContinuousClock.Instant
    /// What wakes it.
    let continuation: CheckedContinuation<Void, any Error>
}

/// The system-wide input idle time as a test drives it: the time since the last input the test recorded, read
/// against the stepped clock, so idleness grows with the clock and no real input reaches the test.
final class SteppedIdle: InputIdleSource {
    /// The clock idleness is measured on.
    private let clock: SteppedClock
    /// The last input anywhere in the session.
    private let lastInput: Mutex<ContinuousClock.Instant>

    /// Idleness measured on `clock`, with input at the clock's current instant.
    init(clock: SteppedClock) {
        self.clock = clock
        lastInput = Mutex(clock.now())
    }

    /// Records input elsewhere in the session now.
    func inputNow() {
        let now = clock.now()
        lastInput.withLock { $0 = now }
    }

    /// The time since the last recorded input.
    func idleNow() -> Duration {
        let last = lastInput.withLock { $0 }
        return clock.now() - last
    }
}
