import FabricCore
import Synchronization
import Testing

/// The account tests' "wait until the code under test got here" helpers. Each returns only once the event it
/// waits for happened, however long the machine takes to get there: a helper that gave up after a bounded number
/// of scheduler turns let `sleepHoldsTheRefreshUntilAWakeAndItsFirstSegment` read the gate before the refresh
/// reached it on a loaded machine. Each test holds the event back for several times the old bound after the
/// waiter started, so a helper that gives up returns with the count still short.
struct TestDoubleWaitTests {
    /// A gate's arrival wait returns only after the arrival, even when that comes long after the wait began.
    @Test(.timeLimit(.minutes(1))) func gateArrivalWaitReturnsOnlyAfterTheArrival() async {
        // Arrange
        let gate = Gate()
        let started = WaiterStart()

        // Act
        let seen = await withTaskGroup(of: Int?.self) { group -> Int? in
            group.addTask {
                started.mark()
                await gate.waitForArrivals(1)
                return gate.arrivals
            }
            await started.waitUntilMarked()
            await settle(turns: Self.heldBackTurns)
            group.addTask {
                _ = await gate.wait()
                return nil
            }
            let first = await group.next() ?? nil
            gate.open()
            await group.waitForAll()
            return first
        }

        // Assert
        #expect(seen == 1)
    }

    /// A manual clock's sleeper wait returns only after the sleeper parked, even when that comes long after the
    /// wait began.
    @Test(.timeLimit(.minutes(1))) func clockSleeperWaitReturnsOnlyAfterTheSleeperParks() async {
        // Arrange
        let clock = ManualClock()
        let started = WaiterStart()

        // Act
        let seen = await withTaskGroup(of: Int?.self) { group -> Int? in
            group.addTask {
                started.mark()
                await clock.waitForSleepers(atLeast: 1)
                return clock.sleeperCount
            }
            await started.waitUntilMarked()
            await settle(turns: Self.heldBackTurns)
            group.addTask {
                try? await clock.sleep(until: clock.now.advanced(by: .seconds(1)), tolerance: nil)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            await group.waitForAll()
            return first
        }

        // Assert
        #expect(seen == 1)
    }

    /// How many scheduler turns the event is held back after the waiter started: four times the 100,000 turns
    /// after which the old helpers gave up.
    private static let heldBackTurns = 400_000
}

/// Marks that a waiter task began, so the test holds the event back from then on.
private final class WaiterStart: Sendable {
    /// Whether the waiter began.
    private let began = Mutex(false)

    /// Not begun.
    init() {}

    /// Records that the waiter began.
    func mark() {
        began.withLock { $0 = true }
    }

    /// Returns once the waiter began, re-reading the mark between scheduler turns.
    func waitUntilMarked() async {
        while !began.withLock({ $0 }) {
            await Task.yield()
        }
    }
}
