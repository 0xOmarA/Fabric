import FabricCore
import FabricPresentation
import FabricTestTime
import Testing

/// `ModelTasks`: a cancelled task counts until its operation returns, and `settled()` and `untilRunning(atMost:)` end
/// on the task ends themselves (backbone 3.7, CR-W13-41).
///
/// The waits under test run as tracked tasks of a manual time source, so `settle()` returns only once a woken waiter has
/// run to its end: what a waiter did is read right after it, with no yield and no deadline.
@MainActor
struct ModelTasksTests {
    /// A cancelled task whose operation is still unwinding stays counted, and the count falls when the operation
    /// returns. The operation waits inside an inner task, which is not cancelled with the outer one, so it goes on
    /// until the latch opens.
    @Test func cancelledTaskStaysCountedUntilItsOperationReturns() async {
        // Arrange
        let tasks = ModelTasks()
        let started = EventLatch()
        let release = EventLatch()
        tasks.spawn {
            started.open()
            _ = await Task { await release.wait() }.value
        }
        await started.wait()

        // Act
        tasks.cancelAll()
        let whileUnwinding = tasks.count
        release.open()
        let end = await tasks.settled()

        // Assert
        #expect(whileUnwinding == 1)
        #expect(end == .reached)
        #expect(tasks.count == 0)
    }

    /// `settled()` waits for a task that a running task starts while the wait is pending, and returns once the last one
    /// has returned.
    @Test func settledWaitsForATaskStartedWhileItWaits() async {
        // Arrange
        let time = ManualTimeSource()
        let activity = time.timeSource.activity
        let tasks = ModelTasks()
        let first = EventLatch()
        let second = EventLatch()
        let settled = EventLatch()
        tasks.spawn(tracked: activity, "first") {
            await first.wait()
            tasks.spawn(tracked: activity, "second") {
                await second.wait()
            }
        }
        let settler: @MainActor () async -> Void = {
            await tasks.settled()
            settled.open()
        }
        activity.root("settler", operation: settler)
        await time.settle()

        // Act
        first.open()
        await time.settle()
        let afterFirst = settled.isOpen
        let runningAfterFirst = tasks.count
        second.open()
        await time.settle()

        // Assert
        #expect(afterFirst == false)
        #expect(runningAfterFirst == 1)
        #expect(settled.isOpen)
        #expect(tasks.count == 0)
    }

    /// `untilRunning(atMost:)` returns when the count falls to the limit, not before, while the rest still run.
    @Test func untilRunningReturnsWhenTheCountFallsToTheLimit() async {
        // Arrange
        let time = ManualTimeSource()
        let activity = time.timeSource.activity
        let tasks = ModelTasks()
        let first = EventLatch()
        let second = EventLatch()
        let reached = EventLatch()
        tasks.spawn(tracked: activity, "first") { await first.wait() }
        tasks.spawn(tracked: activity, "second") { await second.wait() }
        let waiter: @MainActor () async -> Void = {
            if await tasks.untilRunning(atMost: 1) == .reached {
                reached.open()
            }
        }
        activity.root("waiter", operation: waiter)
        await time.settle()
        let beforeAny = reached.isOpen

        // Act
        first.open()
        await time.settle()
        let afterFirst = reached.isOpen
        let runningAfterFirst = tasks.count
        second.open()
        await tasks.settled()

        // Assert
        #expect(beforeAny == false)
        #expect(afterFirst)
        #expect(runningAfterFirst == 1)
    }

    /// A wait already satisfied returns at once, and a pending wait ends `cancelled` when its task is cancelled while the
    /// work still runs.
    @Test func satisfiedWaitReturnsAtOnceAndCancelledWaitEndsCancelled() async {
        // Arrange
        let tasks = ModelTasks()
        let release = EventLatch()
        let idle = await tasks.untilRunning(atMost: 0)
        tasks.spawn { await release.wait() }
        let waiter = Task { await tasks.settled() }

        // Act
        waiter.cancel()
        let end = await waiter.value
        let runningAfterCancel = tasks.count
        release.open()
        await tasks.settled()

        // Assert
        #expect(idle == .reached)
        #expect(end == .cancelled)
        #expect(runningAfterCancel == 1)
    }

    /// Waits cancelled behind a task that never returns leave no entry behind: three waits park, and once all three are
    /// cancelled the root holds no parked wait while the task still runs.
    @Test func cancelledWaitsLeaveNoEntryBehindARunningTask() async {
        // Arrange
        let time = ManualTimeSource()
        let activity = time.timeSource.activity
        let tasks = ModelTasks()
        let release = EventLatch()
        tasks.spawn { await release.wait() }
        var waiters: [Task<TasksWaitEnd, Never>] = []
        for index in 0..<3 {
            let wait: @MainActor () async -> TasksWaitEnd = { await tasks.settled() }
            waiters.append(activity.root("waiter \(index)", operation: wait))
        }
        await time.settle()
        let parkedBefore = tasks.waitCount

        // Act
        var ends: [TasksWaitEnd] = []
        for waiter in waiters {
            waiter.cancel()
            ends.append(await waiter.value)
        }
        let parked = tasks.waitCount
        release.open()
        await tasks.settled()

        // Assert
        #expect(parkedBefore == 3)
        #expect(ends == [.cancelled, .cancelled, .cancelled])
        #expect(parked == 0)
        #expect(tasks.count == 0)
    }

    /// A root counting in a census over a manual clock's activity spawns its tasks as tracked tasks of that activity:
    /// the task is counted from its spawn, parks at the tracked wait it reaches, and leaves the activity when it returns,
    /// so a composed window's model work is part of what the clock's `settle()` waits for (backbone 3.7).
    @Test func spawnOnACensusOverAManualClockIsATrackedTaskOfItsActivity() async {
        // Arrange
        let time = ManualTimeSource()
        let tasks = ModelTasks(census: ResourceCensus(activity: time.timeSource.activity))
        let release = EventLatch()

        // Act
        tasks.spawn { await release.wait() }
        await time.settle()
        let whileWaiting = time.timeSource.activity.snapshot
        release.open()
        await tasks.settled()
        await time.settle()
        let afterReturn = time.timeSource.activity.snapshot

        // Assert
        #expect(whileWaiting?.live == 1)
        #expect(whileWaiting?.parked == ["model"])
        #expect(whileWaiting?.busy == 0)
        #expect(afterReturn?.live == 0)
    }

    /// A root with no tracked activity (a window shell's model, built before the composition's clock exists) spawns a
    /// plain task even when a tracked task spawns it, and the task does not carry the spawner's tracked mark: its wait at
    /// a gate never parks the spawner's slot, so the spawner, running again once the task is held, reads itself busy
    /// (backbone 3.7). A task that inherited the mark would have parked the spawner's slot while the spawner ran.
    @Test func plainTaskOfAnUntrackedRootNeverParksTheTrackedTaskThatSpawnedIt() async {
        // Arrange
        let time = ManualTimeSource()
        let activity = time.timeSource.activity
        let tasks = ModelTasks()
        let gate = ClockFreeLatch()
        let spawner: @MainActor () async -> ActivitySnapshot? = {
            tasks.spawn { await gate.pass() }
            await gate.untilHeld(atLeast: 1)
            return activity.snapshot
        }

        // Act
        let seen = await activity.root("spawner", operation: spawner).value
        gate.open()
        await tasks.settled()

        // Assert
        #expect(seen?.running == ["spawner"])
        #expect(seen?.busy == 1)
        #expect(seen?.parked == [])
        #expect(tasks.count == 0)
    }
}
