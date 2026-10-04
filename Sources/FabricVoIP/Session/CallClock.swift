package import FabricCore

/// A point on the call clock: the time since the clock was opened.
///
/// `TimeSource.continuous` is an existential clock, whose instants cannot be stored or compared without
/// knowing the concrete type, so FabricVoIP measures every call deadline (lifetimes, ICE timeouts, candidate
/// batches, the signalling deadline) as a distance from one origin, the way FabricNet's `NetInstant` does.
/// Sessions carry this type where ES 1.6.4 sketched `ContinuousClock.Instant`, so tests drive the same
/// deadlines with a test clock (Law 14).
package struct CallInstant: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The time since the clock's origin.
    package let sinceOrigin: Duration

    /// The instant `sinceOrigin` after the origin.
    package init(sinceOrigin: Duration) {
        self.sinceOrigin = sinceOrigin
    }

    /// The instant `duration` later.
    package func advanced(by duration: Duration) -> CallInstant {
        CallInstant(sinceOrigin: sinceOrigin + duration)
    }

    /// The duration from `self` to `later`, negative when `later` is earlier.
    package func duration(to later: CallInstant) -> Duration {
        later.sinceOrigin - sinceOrigin
    }

    /// `+<duration>` since the origin; reveals nothing and logs `.public`.
    package var description: String { "+\(sinceOrigin)" }

    /// Orders by distance from the origin.
    package static func < (lhs: CallInstant, rhs: CallInstant) -> Bool { lhs.sinceOrigin < rhs.sinceOrigin }
}

/// The continuous clock of a `TimeSource` opened once, so the registry and the TURN cache read `now` and sleep
/// until an instant without knowing the clock's concrete type.
///
/// ```swift
/// let clock = CallClock(.system)
/// try await clock.sleep(until: clock.now.advanced(by: .seconds(30)))
/// ```
package struct CallClock: Sendable {
    /// The current instant.
    private let reading: @Sendable () -> CallInstant
    /// Sleeps until an instant; throws when the task is cancelled first.
    private let sleeper: @Sendable (CallInstant) async throws(CancellationError) -> Void

    /// A clock over the continuous clock of `time`, with its origin now.
    package init(_ time: TimeSource) {
        self = Self.opened(time.continuous)
    }

    /// The current instant.
    package var now: CallInstant { reading() }

    /// Sleeps until `deadline`, returning at once when it has passed; throws `CancellationError` when the task
    /// is cancelled first.
    package func sleep(until deadline: CallInstant) async throws(CancellationError) {
        try await sleeper(deadline)
    }

    /// Builds the closures over the concrete clock type.
    ///
    /// `Clock.sleep` throws untyped errors, but a clock only ends a sleep early on cancellation, so any error it
    /// throws is reported as `CancellationError`: every caller stops waiting either way.
    private static func opened<Concrete: Clock<Duration>>(_ clock: Concrete) -> CallClock {
        let origin = clock.now
        return CallClock(
            reading: { CallInstant(sinceOrigin: origin.duration(to: clock.now)) },
            sleeper: { deadline throws(CancellationError) in
                do {
                    try await clock.sleep(until: origin.advanced(by: deadline.sinceOrigin), tolerance: nil)
                } catch {
                    throw CancellationError()
                }
            })
    }

    /// A clock from its closures.
    private init(
        reading: @escaping @Sendable () -> CallInstant,
        sleeper: @escaping @Sendable (CallInstant) async throws(CancellationError) -> Void
    ) {
        self.reading = reading
        self.sleeper = sleeper
    }
}
