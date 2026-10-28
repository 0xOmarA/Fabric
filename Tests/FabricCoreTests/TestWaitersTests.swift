import FabricCore
import FabricTestTime
import Testing

/// FabricTestTime's waiters (docs/TESTING.md 2): `CountWaiters`, `EventLatch` and `ClockFreeLatch` resume their waiters on
/// the event itself, and every wait is a tracked wait, so a tracked waiter is idle and `settle()` returns while it waits.
/// Each check reads the journal after `settle()`: what has not happened by then cannot happen without a new event.
struct TestWaitersTests {
    /// Each count waiter resumes exactly when the count reaches its own target, whether the count grows by one or jumps.
    @Test func countWaitersResumeEachWaiterWhenTheCountReachesItsTarget() async {
        // Arrange
        let time = ManualTimeSource()
        let count = CountWaiters()
        let journal = TimeRecorder([String]())
        for target in [2, 4] {
            time.activity.root("waiter \(target)") {
                let outcome = await count.wait(atLeast: target)
                journal.update { $0.append("\(target) \(outcome)") }
            }
        }
        await time.settle()

        // Act
        count.increment()
        await time.settle()
        let afterOne = journal.value
        count.increment()
        await time.settle()
        let afterTwo = journal.value
        count.update(to: 7)
        await time.settle()

        // Assert
        #expect(afterOne.isEmpty)
        #expect(afterTwo == ["2 reached"])
        #expect(journal.value == ["2 reached", "4 reached"])
        #expect(count.waiterCount == 0)
        #expect(time.activity.snapshot?.live == 0)
    }

    /// A count already reached returns at once, and a cancelled waiter returns `.cancelled` and leaves no waiter behind.
    @Test func countWaiterReachedReturnsAtOnceAndACancelledOneReturnsCancelled() async {
        // Arrange
        let time = ManualTimeSource()
        let count = CountWaiters(initial: 3)
        let pending = time.activity.root("pending") { await count.wait(atLeast: 10) }
        await time.settle()

        // Act
        let reached = await count.wait(atLeast: 3)
        pending.cancel()
        let cancelled = await pending.value

        // Assert
        #expect(reached == .reached)
        #expect(cancelled == .cancelled)
        #expect(count.waiterCount == 0)
        #expect(count.count == 3)
    }

    /// An event latch keeps its waiters parked until it opens, then lets every wait through, including later ones.
    @Test func eventLatchParksWaitersUntilItOpensAndLetsLaterWaitsThrough() async {
        // Arrange
        let time = ManualTimeSource()
        let latch = EventLatch()
        let journal = TimeRecorder([String]())
        time.activity.root("waiter") {
            let outcome = await latch.wait()
            journal.update { $0.append("\(outcome)") }
        }
        await time.settle()
        let beforeOpen = journal.value

        // Act
        latch.open()
        await time.settle()
        let later = await latch.wait()

        // Assert
        #expect(beforeOpen.isEmpty)
        #expect(journal.value == ["opened"])
        #expect(later == .opened)
        #expect(latch.isOpen)
        #expect(time.activity.snapshot?.live == 0)
    }

    /// A clock-free latch holds every passer while closed (idle, so `settle()` returns), lets them all go on `open()`,
    /// passes later tasks straight through, and holds again once closed; a held task that is cancelled goes without
    /// opening the gate.
    @Test func clockFreeLatchHoldsPassersUntilOpenedAndAgainOnceClosed() async {
        // Arrange
        let time = ManualTimeSource()
        let latch = ClockFreeLatch()
        let passed = CountWaiters()
        for name in ["writer", "reader"] {
            time.activity.root(name) {
                await latch.pass()
                passed.increment()
            }
        }
        await latch.untilHeld(atLeast: 2)
        await time.settle()
        let heldBeforeOpen = latch.heldCount
        let passedBeforeOpen = passed.count

        // Act
        latch.open()
        await time.settle()
        let throughOpen = await latch.pass()
        latch.close()
        let late = time.activity.root("late") { await latch.pass() }
        await latch.untilArrivals(atLeast: 4)
        await time.settle()
        let heldAfterClose = latch.heldCount
        late.cancel()
        let lateOutcome = await late.value

        // Assert
        #expect(heldBeforeOpen == 2)
        #expect(passedBeforeOpen == 0)
        #expect(passed.count == 2)
        #expect(throughOpen == .opened)
        #expect(heldAfterClose == 1)
        #expect(lateOutcome == .cancelled)
        #expect(latch.heldCount == 0)
        #expect(latch.arrivalCount == 4)
        #expect(latch.isOpen == false)
    }
}
