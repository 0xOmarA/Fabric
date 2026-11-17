import FabricCore
import FabricPresentation
import FabricTestTime
import Testing

@testable import FabricUI

/// `AttemptRunner` on an injected clock (backbone 3.7, CR-W13-41): the deadline is a tracked sleep of the time source,
/// so the attempt has ended when `advance` returns, and `operationSettled()` waits for the operation alone.
@MainActor
struct AttemptRunnerTests {
    /// An operation that does not answer ends `timedOut` exactly at the limit, read as soon as the clock moved there,
    /// and its late value is discarded.
    @Test func silentOperationTimesOutWhenTheClockReachesTheLimit() async {
        // Arrange
        let time = ManualTimeSource()
        let runner = AttemptRunner<Int>(time: time.timeSource)
        let release = EventLatch()
        var ends: [RunEnd<Int>] = []
        runner.start(limit: .seconds(30)) {
            await release.wait()
            return 7
        } ended: { end in
            ends.append(end)
        }
        await time.clock(of: .continuous).sleepers(atLeast: 1)

        // Act
        await time.advance(by: .seconds(30) - .milliseconds(1))
        let justBefore = ends
        await time.advance(by: .milliseconds(1))
        let atTheLimit = ends
        release.open()
        await runner.operationSettled()

        // Assert
        #expect(justBefore.isEmpty)
        #expect(atTheLimit == [.timedOut])
        #expect(ends == [.timedOut])
        #expect(runner.discarded == 1)
        #expect(runner.runningTasks == 0)
        #expect(time.sleeperCount == 0)
    }

    /// `operationSettled()` returns once the operation has answered, with its value delivered and the deadline gone,
    /// and not while the operation still runs.
    ///
    /// The settler is a tracked task, so after `settle()` it has either parked in `operationSettled()` or run to its
    /// end; the operation is not tracked, so the test awaits the settler itself once it lets the operation answer.
    @Test func operationSettledWaitsForTheOperationAlone() async {
        // Arrange
        let time = ManualTimeSource()
        let activity = time.timeSource.activity
        let runner = AttemptRunner<Int>(time: time.timeSource)
        let release = EventLatch()
        let settled = EventLatch()
        var ends: [RunEnd<Int>] = []
        runner.start(limit: .seconds(30)) {
            await release.wait()
            return 7
        } ended: { end in
            ends.append(end)
        }
        let settler: @MainActor () async -> Void = {
            await runner.operationSettled()
            settled.open()
        }
        let settling = activity.root("settler", operation: settler)
        await time.settle()

        // Act
        let whileRunning = settled.isOpen
        release.open()
        await settling.value
        let endsWhenSettled = ends
        await time.settle()

        // Assert
        #expect(whileRunning == false)
        #expect(endsWhenSettled == [.finished(7)])
        #expect(time.sleeperCount == 0)
    }

    /// A cancelled attempt is never delivered: its operation stays counted until it returns, and then its value is
    /// discarded.
    @Test func cancelledAttemptIsCountedUntilItReturnsAndNeverDelivered() async {
        // Arrange
        let time = ManualTimeSource()
        let runner = AttemptRunner<Int>(time: time.timeSource)
        let release = EventLatch()
        var ends: [RunEnd<Int>] = []
        runner.start(limit: .seconds(30)) {
            _ = await Task { await release.wait() }.value
            return 7
        } ended: { end in
            ends.append(end)
        }
        await time.clock(of: .continuous).sleepers(atLeast: 1)

        // Act
        runner.cancel()
        await time.settle()
        let whileUnwinding = runner.runningTasks
        release.open()
        await runner.operationSettled()

        // Assert
        #expect(whileUnwinding == 1)
        #expect(ends.isEmpty)
        #expect(runner.discarded == 1)
        #expect(runner.runningTasks == 0)
        #expect(time.sleeperCount == 0)
    }
}
