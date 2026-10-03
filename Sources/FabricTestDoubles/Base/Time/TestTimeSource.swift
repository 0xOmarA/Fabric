package import FabricCore

/// The two clocks of a `TimeSource`, driven by a test (backbone 3.7).
///
/// The continuous clock counts machine sleep and the suspending clock does not, and every deadline in Fabric
/// picks one of them on purpose. A test therefore needs to move them apart: `advanceAwake(by:)` is time the
/// machine spent running, so both clocks move, and `sleepMachine(for:)` is time it spent asleep, so only the
/// continuous clock moves. Local wall-clock jumps are not modelled because no decision reads the wall clock
/// (Law 14): a test that must show a jump changes nothing here and asserts that the decision did not change.
///
/// ```swift
/// let clocks = TestTimeSource()
/// let deadlines = Deadlines(time: clocks.timeSource)
/// clocks.sleepMachine(for: .seconds(90))
/// ```
package final class TestTimeSource: Sendable {
    /// The continuous clock: moves on awake time and on machine sleep.
    package let continuous = TestClock()
    /// The suspending clock: moves on awake time only.
    package let suspending = TestClock()

    /// Both clocks at their starting instants.
    package init() {}

    /// The clocks in the shape components take them.
    package var timeSource: TimeSource {
        TimeSource(continuous: continuous, suspending: suspending)
    }

    /// Time the machine spent running: both clocks move.
    package func advanceAwake(by duration: Duration) {
        continuous.advance(by: duration)
        suspending.advance(by: duration)
    }

    /// Time the machine spent asleep: only the continuous clock moves, so awake-time staleness stays put
    /// while deadlines and observation windows see the gap.
    package func sleepMachine(for duration: Duration) {
        continuous.advance(by: duration)
    }

    /// Waits until `count` tasks are parked on one of the clocks, so a test advances time only after the code
    /// under test has gone to sleep. Gives up after a bounded number of scheduler turns rather than hanging.
    package func waitForSleepers(_ count: Int, on kind: TestClockKind) async -> SleeperWait {
        let clock = clock(of: kind)
        for _ in 0..<Self.schedulerTurns {
            if clock.sleeperCount >= count {
                return .reached
            }
            await Task.yield()
        }
        return .gaveUp(parked: clock.sleeperCount)
    }

    /// The clock a kind names.
    private func clock(of kind: TestClockKind) -> TestClock {
        switch kind {
        case .continuous: continuous
        case .suspending: suspending
        }
    }

    /// How many times `waitForSleepers` yields before it gives up.
    private static let schedulerTurns = 100_000
}

/// One of the two clocks of a `TestTimeSource`.
package enum TestClockKind: Sendable, Hashable {
    /// The clock that counts machine sleep.
    case continuous
    /// The clock that stops while the machine sleeps.
    case suspending
}

/// How `TestTimeSource.waitForSleepers` ended.
package enum SleeperWait: Sendable, Equatable {
    /// At least the asked number of tasks are parked.
    case reached
    /// The scheduler ran out of turns with only this many parked.
    case gaveUp(parked: Int)
}
