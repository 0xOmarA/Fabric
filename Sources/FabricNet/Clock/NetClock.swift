package import FabricCore

/// A point on the coordinator's continuous clock: the time since the clock was made.
///
/// `TimeSource.continuous` is an existential clock, whose instants cannot be stored or compared across
/// calls without knowing the concrete type, so FabricNet measures every deadline, pause, breaker period and
/// debounce as a distance from one origin taken when the coordinator starts. Tests drive the same clock with
/// a test clock and see the same numbers (Law 14). Breaker answers carry this type where ES 1.3.5 sketched
/// `ContinuousClock.Instant`, so a test clock can produce them.
package struct NetInstant: Sendable, Hashable, Comparable {
    /// The time since the coordinator's clock origin.
    package let sinceOrigin: Duration

    /// The instant `sinceOrigin` after the origin.
    package init(sinceOrigin: Duration) {
        self.sinceOrigin = sinceOrigin
    }

    /// The instant `duration` later.
    package func advanced(by duration: Duration) -> NetInstant {
        NetInstant(sinceOrigin: sinceOrigin + duration)
    }

    /// The duration from `self` to `later`, negative when `later` is earlier.
    package func duration(to later: NetInstant) -> Duration {
        later.sinceOrigin - sinceOrigin
    }

    /// Orders by distance from the origin.
    package static func < (lhs: NetInstant, rhs: NetInstant) -> Bool { lhs.sinceOrigin < rhs.sinceOrigin }
}

/// The continuous clock of `TimeSource` opened once, so FabricNet reads `now` and sleeps until an instant
/// without knowing the clock's concrete type (the same shape as FabricWork's engine clock).
package struct NetClock: Sendable {
    /// The current instant.
    private let reading: @Sendable () -> NetInstant
    /// Sleeps until an instant; throws when the task is cancelled first.
    private let sleeper: @Sendable (NetInstant) async throws(CancellationError) -> Void

    /// A clock over the continuous clock of `time`, with its origin now.
    package init(_ time: TimeSource) {
        self = Self.opened(time.continuous)
    }

    /// The current instant.
    package var now: NetInstant { reading() }

    /// Sleeps until `deadline`, returning at once when it has passed; throws `CancellationError` when the task
    /// is cancelled first.
    package func sleep(until deadline: NetInstant) async throws(CancellationError) {
        try await sleeper(deadline)
    }

    /// Sleeps for `duration` from now.
    package func sleep(for duration: Duration) async throws(CancellationError) {
        try await sleeper(now.advanced(by: duration))
    }

    /// Builds the closures over the concrete clock type.
    ///
    /// `Clock.sleep` throws untyped errors, but a clock only ends a sleep early on cancellation, so any error
    /// it throws is reported as `CancellationError`: every caller stops waiting either way.
    private static func opened<Concrete: Clock<Duration>>(_ clock: Concrete) -> NetClock {
        if let system = clock as? ContinuousClock {
            return onSystemClock(system)
        }
        let origin = clock.now
        return NetClock(
            reading: { NetInstant(sinceOrigin: origin.duration(to: clock.now)) },
            sleeper: { deadline throws(CancellationError) in
                do {
                    try await clock.sleep(until: origin.advanced(by: deadline.sinceOrigin), tolerance: nil)
                } catch {
                    throw CancellationError()
                }
            })
    }

    /// The system's continuous clock, the coordinator's clock in every process: its sleeps are `SystemSleep`, which a
    /// cancellation releases at once, since every exchange's deadline watch is cancelled when the exchange completes.
    private static func onSystemClock(_ clock: ContinuousClock) -> NetClock {
        let origin = clock.now
        return NetClock(
            reading: { NetInstant(sinceOrigin: origin.duration(to: clock.now)) },
            sleeper: { deadline throws(CancellationError) in
                try await SystemSleep.sleep(until: origin.advanced(by: deadline.sinceOrigin))
            })
    }

    /// A clock from its closures.
    private init(
        reading: @escaping @Sendable () -> NetInstant,
        sleeper: @escaping @Sendable (NetInstant) async throws(CancellationError) -> Void
    ) {
        self.reading = reading
        self.sleeper = sleeper
    }
}
