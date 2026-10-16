import Synchronization

/// A one-way switch that a concurrent task flips and a test reads, for asserting that something has not
/// happened yet.
final class Flag: Sendable {
    /// The switch.
    private let state = Mutex(false)

    /// Flips the switch on.
    func raise() {
        state.withLock { $0 = true }
    }

    /// Whether the switch was flipped.
    var isRaised: Bool {
        state.withLock { $0 }
    }
}

/// A clock whose time moves only when a sleeper asks it to: each sleep returns at once with the clock set to the
/// sleep's deadline. Tests of `eventually` poll on it, so the number of polls and the moment of the timeout follow
/// from the timeout and the interval alone, however loaded the machine is.
final class SteppedClock: Clock, Sendable {
    /// A point on the stepped clock: the time slept since the clock was made.
    struct Instant: InstantProtocol {
        /// Time slept since the clock was made.
        let sinceStart: Duration

        /// The instant `duration` later.
        func advanced(by duration: Duration) -> Instant {
            Instant(sinceStart: sinceStart + duration)
        }

        /// The time from this instant to `other`.
        func duration(to other: Instant) -> Duration {
            other.sinceStart - sinceStart
        }

        /// Earlier instants order first.
        static func < (lhs: Instant, rhs: Instant) -> Bool {
            lhs.sinceStart < rhs.sinceStart
        }
    }

    /// The clock's current time, moved only by `sleep(until:tolerance:)`.
    private let current = Mutex(Instant(sinceStart: .zero))

    /// The current time.
    var now: Instant {
        current.withLock { $0 }
    }

    /// The clock moves in whatever steps its sleepers ask for.
    var minimumResolution: Duration {
        .zero
    }

    /// The time slept since the clock was made, which a test compares with the intervals it expects.
    var slept: Duration {
        now.sinceStart
    }

    /// Moves the clock to `deadline` (never backwards) and returns at once; a cancelled task's sleep throws, as a
    /// real clock's does.
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        try Task.checkCancellation()
        current.withLock { $0 = max($0, deadline) }
    }
}

/// A body that ignores cancellation and ends only when the test lets it go, standing for an intent engine's
/// `outcome()` wait that does not end on cancellation; the tests of `withinDeadline` bound it.
final class StuckBody: Sendable {
    /// The waiters while the body is held, or that it was let go.
    private let state = Mutex(StuckBodyState.held([]))
    /// Raised once a wait has ended.
    let ended = Flag()

    /// Waits, whatever cancellation says, until `letGo()`.
    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let free = state.withLock { state -> Bool in
                switch state {
                case .held(let waiters):
                    state = .held(waiters + [continuation])
                    return false
                case .letGo:
                    return true
                }
            }
            if free {
                continuation.resume()
            }
        }
        ended.raise()
    }

    /// Ends every wait, present and future.
    func letGo() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            switch state {
            case .held(let waiters):
                state = .letGo
                return waiters
            case .letGo:
                return []
            }
        }
        waiters.forEach { $0.resume() }
    }

    /// Lets the body go after `limit` on the continuous clock unless the returned task is cancelled first: a guard
    /// against a hang, never a synchronisation, so a wait that would block until the body ends fails its test after
    /// `limit` instead of hanging the run.
    func letGo(after limit: Duration) -> Task<Void, Never> {
        Task {
            do {
                try await Task.sleep(for: limit)
            } catch {
                /* cancelled: the test ended first and lets the body go itself */
                return
            }
            letGo()
        }
    }
}

/// Whether a `StuckBody` still holds its waiters.
private enum StuckBodyState {
    /// Held, with the waits so far.
    case held([CheckedContinuation<Void, Never>])
    /// Let go: every wait ends at once.
    case letGo
}
