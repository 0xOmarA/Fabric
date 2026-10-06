/// Elapsed time and sleeps on an injected clock (backbone 3.7): instants of an existential `Clock` cannot be
/// compared, so the runtime measures every instant as the duration since the clock was opened.
///
/// The watchdog and the yield escalation open the suspending clock (awake time: a sleep in between never makes a
/// request look stalled), backoff and ring ends the continuous one.
///
/// ```swift
/// let awake = MeasuredClock(time.suspending)
/// let started = awake.elapsed()
/// try await awake.sleep(for: .seconds(5))
/// ```
package struct MeasuredClock: Sendable {
    /// The duration since the clock was opened.
    private let read: @Sendable () -> Duration
    /// Sleeps until the clock reads at least the given duration since it was opened.
    private let sleepUntil: @Sendable (Duration) async throws(CancellationError) -> Void

    /// A clock over `clock`, opened now.
    package init(_ clock: any Clock<Duration>) {
        self = Self.opened(clock)
    }

    /// The duration since the clock was opened.
    package func elapsed() -> Duration {
        read()
    }

    /// Sleeps for `duration`; throws when the calling task is cancelled.
    package func sleep(for duration: Duration) async throws(CancellationError) {
        try await sleepUntil(read() + duration)
    }

    /// Sleeps until the clock reads `reading`; returns at once when it already does.
    package func sleep(until reading: Duration) async throws(CancellationError) {
        try await sleepUntil(reading)
    }

    /// Builds the closures over the concrete clock type; any error a clock's sleep throws ends the wait as a
    /// cancellation, since every caller stops waiting either way.
    private static func opened<Concrete: Clock<Duration>>(_ clock: Concrete) -> MeasuredClock {
        let start = clock.now
        return MeasuredClock(
            read: { start.duration(to: clock.now) },
            sleepUntil: { reading throws(CancellationError) in
                do {
                    try await clock.sleep(until: start.advanced(by: reading), tolerance: nil)
                } catch {
                    throw CancellationError()
                }
            })
    }

    /// A clock from its closures.
    private init(read: @escaping @Sendable () -> Duration, sleepUntil: @escaping @Sendable (Duration) async throws(CancellationError) -> Void) {
        self.read = read
        self.sleepUntil = sleepUntil
    }
}
