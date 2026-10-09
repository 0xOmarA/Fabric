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
