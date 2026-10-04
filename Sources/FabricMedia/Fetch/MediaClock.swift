/// A point on one of the media repository's clocks: the time since the clock was opened.
///
/// `TimeSource`'s clocks are existential, so the repository measures backoff (continuous clock) and the
/// hourly attempt budget (suspending clock: awake time, ES 1.5.2) as distances from an origin, as FabricNet's
/// `NetInstant` does; tests drive the same clocks with a test clock.
package struct MediaInstant: Sendable, Hashable, Comparable {
    /// The time since the clock's origin.
    package let sinceOrigin: Duration

    /// The instant `sinceOrigin` after the origin.
    package init(sinceOrigin: Duration) {
        self.sinceOrigin = sinceOrigin
    }

    /// The instant `duration` later.
    package func advanced(by duration: Duration) -> MediaInstant {
        MediaInstant(sinceOrigin: sinceOrigin + duration)
    }

    /// Orders by distance from the origin.
    package static func < (lhs: MediaInstant, rhs: MediaInstant) -> Bool { lhs.sinceOrigin < rhs.sinceOrigin }
}

/// One clock of `TimeSource` opened at an origin, read and slept on without knowing its concrete type.
struct MediaClock: Sendable {
    /// The current instant.
    private let reading: @Sendable () -> MediaInstant
    /// Sleeps until an instant; throws when the task is cancelled first.
    private let sleeper: @Sendable (MediaInstant) async throws(CancellationError) -> Void

    /// The clock `clock`, with its origin now.
    init(_ clock: any Clock<Duration>) {
        self = Self.opened(clock)
    }

    /// The current instant.
    var now: MediaInstant { reading() }

    /// Sleeps until `deadline`; throws `CancellationError` when the task is cancelled first.
    func sleep(until deadline: MediaInstant) async throws(CancellationError) {
        try await sleeper(deadline)
    }

    /// Builds the closures over the concrete clock type; a clock only ends a sleep early on cancellation, so
    /// any error it throws is reported as `CancellationError`.
    private static func opened<Concrete: Clock<Duration>>(_ clock: Concrete) -> MediaClock {
        let origin = clock.now
        return MediaClock(
            reading: { MediaInstant(sinceOrigin: origin.duration(to: clock.now)) },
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
        reading: @escaping @Sendable () -> MediaInstant,
        sleeper: @escaping @Sendable (MediaInstant) async throws(CancellationError) -> Void
    ) {
        self.reading = reading
        self.sleeper = sleeper
    }
}
