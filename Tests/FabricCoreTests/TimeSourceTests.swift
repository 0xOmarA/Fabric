import FabricCore
import Synchronization
import Testing

/// `TimeSource.continuousNow` and `ContinuousReading` (backbone 3.7, CR-W6-4): the `ContinuousClock` instants of
/// receipts, commit contexts and attention facts come from the injected continuous clock.
struct TimeSourceTests {
    /// The system clocks read exactly the system's continuous instant, so production behaviour is unchanged.
    @Test func systemSourceReadsTheSystemContinuousInstant() {
        // Arrange
        let before = ContinuousClock.now

        // Act
        let reading = TimeSource.system.continuousNow

        // Assert
        let after = ContinuousClock.now
        #expect(before <= reading)
        #expect(reading <= after)
    }

    /// A clock that cannot state its readings is anchored once per source: every copy of the source reads the same
    /// timeline, and the readings move exactly as the clock moves (an hour on the clock is an hour between readings,
    /// whatever the real time).
    @Test func copiesOfASourceShareOneTimelineThatMovesWithItsClock() {
        // Arrange
        let clock = SteppedClock()
        let source = TimeSource(continuous: clock, suspending: clock)
        let copy = source
        let first = source.continuousNow

        // Act
        clock.advance(by: .seconds(3_600))

        // Assert
        #expect(first.duration(to: source.continuousNow) == .seconds(3_600))
        #expect(source.continuousNow == copy.continuousNow)
    }

    /// A clock that states its readings gives every source made over it the same instants, even sources made after the
    /// clock moved, so components that each wrap the process's clock compare their instants directly.
    @Test func statingClockGivesSourcesMadeAtDifferentTimesTheSameInstants() {
        // Arrange
        let clock = StatingClock()
        let early = TimeSource(continuous: clock, suspending: clock)
        clock.advance(by: .seconds(130))

        // Act
        let late = TimeSource(continuous: clock, suspending: clock)

        // Assert
        #expect(early.continuousNow == late.continuousNow)
        #expect(late.continuousNow == clock.continuousInstant)
    }
}

/// A clock moved by hand that cannot state its readings as `ContinuousClock` instants.
private final class SteppedClock: Clock, Sendable {
    /// The time since the clock started.
    private let offset = Mutex(Duration.zero)

    /// The current reading.
    var now: SteppedInstant {
        SteppedInstant(offset: offset.withLock { $0 })
    }

    /// One nanosecond.
    var minimumResolution: Duration { .nanoseconds(1) }

    /// Nothing in these tests sleeps; returns at once.
    func sleep(until deadline: SteppedInstant, tolerance: Duration?) async throws {}

    /// Moves the clock forward.
    func advance(by duration: Duration) {
        offset.withLock { $0 += duration }
    }
}

/// A clock moved by hand that states its readings: a fixed anchor plus its offset.
private final class StatingClock: ContinuousInstantClock, Sendable {
    /// The time since the clock started.
    private let offset = Mutex(Duration.zero)
    /// The system instant the clock's start stands for.
    private let anchor = ContinuousClock.now

    /// The current reading.
    var now: SteppedInstant {
        SteppedInstant(offset: offset.withLock { $0 })
    }

    /// The reading as a `ContinuousClock` instant.
    var continuousInstant: ContinuousClock.Instant {
        anchor.advanced(by: now.offset)
    }

    /// One nanosecond.
    var minimumResolution: Duration { .nanoseconds(1) }

    /// Nothing in these tests sleeps; returns at once.
    func sleep(until deadline: SteppedInstant, tolerance: Duration?) async throws {}

    /// Moves the clock forward.
    func advance(by duration: Duration) {
        offset.withLock { $0 += duration }
    }
}

/// An instant of the hand-moved clocks.
private struct SteppedInstant: InstantProtocol {
    /// The time since the clock started.
    let offset: Duration

    /// The instant `duration` later.
    func advanced(by duration: Duration) -> SteppedInstant {
        SteppedInstant(offset: offset + duration)
    }

    /// The duration to `other`.
    func duration(to other: SteppedInstant) -> Duration {
        other.offset - offset
    }

    /// Orders by offset.
    static func < (lhs: SteppedInstant, rhs: SteppedInstant) -> Bool { lhs.offset < rhs.offset }
}
