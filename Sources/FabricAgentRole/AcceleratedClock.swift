package import FabricCore

/// A system clock running a fixed number of times faster (PN-S28b's accelerated timing: the 5-minute safety pass every
/// 300 ms), used only by bundles assembled for a test suite (`AgentLaunchOptions`).
///
/// An instant is the base clock's elapsed time since the clock was made, multiplied by the rate; a sleep of `d` sleeps
/// `d / rate` on the base clock, so a `ContinuousClock` base keeps counting sleep and a `SuspendingClock` base stops
/// during it, as the runtime's two clocks must (backbone 3.7). Its readings are also `ContinuousClock` instants (the
/// system instant when the clock was made plus its offset), so the agent's receipts and commit contexts share its
/// timeline (CR-W6-4).
///
/// ```swift
/// let awake = AcceleratedClock(base: SuspendingClock(), rate: AcceleratedClock.suiteRate)
/// try await awake.sleep(for: .seconds(300))          // 300 ms of real time
/// ```
package struct AcceleratedClock: ContinuousInstantClock, Sendable {
    /// The rate of the test suites' accelerated timing.
    package static let suiteRate: Int64 = 1_000

    /// A point on the clock, as the scaled distance from the clock's start.
    package struct Instant: InstantProtocol, Hashable, Sendable {
        /// Scaled time since the clock started.
        package let offset: Duration

        /// The instant `duration` later.
        package func advanced(by duration: Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        /// The duration from `self` to `other`.
        package func duration(to other: Instant) -> Duration {
            other.offset - offset
        }

        /// Orders by offset.
        package static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    /// The system instant the clock's start stands for.
    private let anchor: ContinuousClock.Instant
    /// The base clock's elapsed time since this clock was made.
    private let elapsed: @Sendable () -> Duration
    /// Sleeps on the base clock.
    private let baseSleep: @Sendable (Duration) async throws -> Void
    /// Clock time per unit of base time, at least 1.
    private let rate: Int64

    /// A clock over `base` running `rate` times faster.
    package init<Base: Clock<Duration>>(base: Base, rate: Int64) {
        let start = base.now
        anchor = .now
        elapsed = { start.duration(to: base.now) }
        baseSleep = { duration in try await base.sleep(for: duration) }
        self.rate = max(rate, 1)
    }

    /// The current instant.
    package var now: Instant {
        Instant(offset: elapsed() * rate)
    }

    /// The current instant as a `ContinuousClock` instant: the anchor moved by the clock's offset.
    package var continuousInstant: ContinuousClock.Instant {
        anchor.advanced(by: now.offset)
    }

    /// The base clock's resolution, scaled.
    package var minimumResolution: Duration {
        .nanoseconds(1) * rate
    }

    /// Sleeps until `deadline`, sleeping the scaled remainder on the base clock.
    package func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let remaining = now.duration(to: deadline)
        guard remaining > .zero else {
            return
        }
        try await baseSleep(remaining / rate)
    }
}
