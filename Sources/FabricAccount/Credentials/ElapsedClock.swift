/// The continuous clock of a `TimeSource`, opened once so FabricAccount's credential components can read it
/// and sleep on it without knowing the clock's concrete type (backbone 3.7, Law 14).
///
/// `TimeSource.continuous` is an existential clock whose instants cannot be stored or compared across calls,
/// so every reading is a distance from the instant the clock was opened. The continuous clock counts machine
/// sleep, which is what the homeserver-clock estimate needs: time asleep is time the server's clock moved.
///
/// ```swift
/// let clock = ElapsedClock(time.continuous)
/// let start = clock.now
/// try await clock.sleep(until: start.advanced(by: .seconds(5)))
/// ```
package struct ElapsedClock: Sendable {
    /// Reads the current instant.
    private let reading: @Sendable () -> ElapsedInstant
    /// Sleeps until an instant; throws when the task is cancelled first.
    private let sleeper: @Sendable (ElapsedInstant) async throws(CancellationError) -> Void

    /// `clock`, with its origin now.
    package init(_ clock: any Clock<Duration>) {
        self = Self.opened(clock)
    }

    /// The current instant.
    package var now: ElapsedInstant { reading() }

    /// Sleeps until `deadline`, returning at once when it has passed; throws `CancellationError` when the task
    /// is cancelled first.
    package func sleep(until deadline: ElapsedInstant) async throws(CancellationError) {
        try await sleeper(deadline)
    }

    /// Builds the closures over the concrete clock type. A clock ends a sleep early only on cancellation, so any
    /// error it throws is reported as `CancellationError`.
    private static func opened<Concrete: Clock<Duration>>(_ clock: Concrete) -> ElapsedClock {
        let origin = clock.now
        return ElapsedClock(
            reading: { ElapsedInstant(sinceOrigin: origin.duration(to: clock.now)) },
            sleeper: { deadline throws(CancellationError) in
                do {
                    try await clock.sleep(until: origin.advanced(by: deadline.sinceOrigin), tolerance: nil)
                } catch {
                    throw CancellationError()
                }
            })
    }

    /// A clock of its closures.
    private init(
        reading: @escaping @Sendable () -> ElapsedInstant,
        sleeper: @escaping @Sendable (ElapsedInstant) async throws(CancellationError) -> Void
    ) {
        self.reading = reading
        self.sleeper = sleeper
    }
}

/// A point on an `ElapsedClock`: the time since the clock was opened.
package struct ElapsedInstant: Sendable, Hashable, Comparable {
    /// The time since the origin.
    package let sinceOrigin: Duration

    /// The instant `sinceOrigin` after the origin.
    package init(sinceOrigin: Duration) {
        self.sinceOrigin = sinceOrigin
    }

    /// The instant `duration` later.
    package func advanced(by duration: Duration) -> ElapsedInstant {
        ElapsedInstant(sinceOrigin: sinceOrigin + duration)
    }

    /// The duration from `self` to `later`, negative when `later` is earlier.
    package func duration(to later: ElapsedInstant) -> Duration {
        later.sinceOrigin - sinceOrigin
    }

    /// Orders by distance from the origin.
    package static func < (lhs: ElapsedInstant, rhs: ElapsedInstant) -> Bool { lhs.sinceOrigin < rhs.sinceOrigin }
}
