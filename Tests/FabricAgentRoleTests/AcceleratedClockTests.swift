import FabricAgentRole
import FabricCore
import Synchronization
import Testing

/// The accelerated agent's clock states its readings as `ContinuousClock` instants (backbone 3.7, CR-W6-4), so the
/// coordinator's receipts, the sync engine's commit contexts and the runtime's job transactions, each made over its own
/// `TimeSource`, share one scaled timeline.
struct AcceleratedClockTests {
    /// 300 ms of base time are 300 s on the accelerated clock, and a source made after them reads the same instant as
    /// one made at the start.
    @Test func sourcesMadeAtDifferentTimesShareTheScaledTimeline() {
        // Arrange
        let base = SteppedBaseClock()
        let clock = AcceleratedClock(base: base, rate: AcceleratedClock.suiteRate)
        let early = TimeSource(continuous: clock, suspending: clock)
        let start = early.continuousNow
        base.advance(by: .milliseconds(300))

        // Act
        let late = TimeSource(continuous: clock, suspending: clock)

        // Assert
        #expect([early.continuousNow, late.continuousNow].map { start.duration(to: $0) } == [.seconds(300), .seconds(300)])
    }
}

/// A base clock moved by hand, so the accelerated clock's readings are exact.
private final class SteppedBaseClock: Clock, Sendable {
    /// The time since the clock started.
    private let offset = Mutex(Duration.zero)

    /// The current reading.
    var now: SteppedBaseInstant {
        SteppedBaseInstant(offset: offset.withLock { $0 })
    }

    /// One nanosecond.
    var minimumResolution: Duration { .nanoseconds(1) }

    /// Nothing in this test sleeps; returns at once.
    func sleep(until deadline: SteppedBaseInstant, tolerance: Duration?) async throws {}

    /// Moves the clock forward.
    func advance(by duration: Duration) {
        offset.withLock { $0 += duration }
    }
}

/// An instant of the stepped base clock.
private struct SteppedBaseInstant: InstantProtocol {
    /// The time since the clock started.
    let offset: Duration

    /// The instant `duration` later.
    func advanced(by duration: Duration) -> SteppedBaseInstant {
        SteppedBaseInstant(offset: offset + duration)
    }

    /// The duration to `other`.
    func duration(to other: SteppedBaseInstant) -> Duration {
        other.offset - offset
    }

    /// Orders by offset.
    static func < (lhs: SteppedBaseInstant, rhs: SteppedBaseInstant) -> Bool { lhs.offset < rhs.offset }
}
