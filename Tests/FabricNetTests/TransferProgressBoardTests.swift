import FabricAPI
import FabricCore
@testable import FabricNet
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// `TransferProgressBoard`: a follower cancelled while the board is delivering a value to another follower
/// unsubscribes without blocking the publisher. Both followers are tracked tasks preferring `HookedTaskExecutor`, and
/// the publication starts only once the activity is quiescent (both parked in their `TrackedStream`) and the executor
/// has drained (both suspensions complete), so the delivery always resumes a suspended follower and enqueues it from
/// inside the publisher's `yield`. The armed action there cancels the other follower, whose `onTermination` takes the
/// board's lock on the publishing thread; a board that yields while holding that lock takes it again and the child
/// process dies, which is the deadlock that hung the integration suite (a URLSession thread yielding under the board
/// lock while a cancelled task's `onTermination` waited for it) in its deterministic form. The report names where the
/// cancellation ran and which follower was parked then, so a run where it did not happen inside the publication fails
/// instead of passing.
struct TransferProgressBoardTests {
    /// A received-bytes follower of another trace, cancelled during delivery, ends with nothing while the
    /// delivered follower gets its count.
    @Test func receivedBytesFollowerCancelledDuringDeliveryUnsubscribesWithoutBlocking() async {
        // Arrange
        let total = 4_096

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) { [total = total as Int] in
            let board = TransferProgressBoard(clock: OpenedClock.continuous(of: ManualTimeSource().timeSource))
            let delivered = RequestTrace(id: .random(), attempt: 1)
            let report = await BoardDeliveryRace.run(
                delivered: board.receivedBytes(of: delivered.id), cancelled: board.receivedBytes(of: .random()),
                count: { Int64($0.total) }
            ) {
                board.recordReceived(total, trace: delivered, publication: .final)
            }
            print(report)
        }

        // Assert
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        #expect(output.contains("delivered=[\(total)] cancelled=[] in=publishing parked=board.cancelled"))
    }

    /// A transfer follower of another transfer, cancelled during delivery, ends with nothing while the
    /// delivered follower gets its progress.
    @Test func transferFollowerCancelledDuringDeliveryUnsubscribesWithoutBlocking() async {
        // Arrange
        let completed: Int64 = 8_192

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) { [completed = completed as Int64] in
            let board = TransferProgressBoard(clock: OpenedClock.continuous(of: ManualTimeSource().timeSource))
            let delivered = TransferID(owner: "delivered", part: .original)
            let report = await BoardDeliveryRace.run(
                delivered: board.progress(of: delivered),
                cancelled: board.progress(of: TransferID(owner: "cancelled", part: .original)),
                count: { $0.completedBytes }
            ) {
                board.recordTransfer(
                    TransferProgress(completedBytes: completed, totalBytes: .known(completed)), of: delivered, publication: .final)
            }
            print(report)
        }

        // Assert
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        #expect(output.contains("delivered=[\(completed)] cancelled=[] in=publishing parked=board.cancelled"))
    }
}

/// One board publication raced against the cancellation of a follower that does not receive it, set up so the
/// cancellation runs inside the publisher's `yield` on every run.
enum BoardDeliveryRace {
    /// Follows `delivered` and `cancelled` from two tracked followers preferring a `HookedTaskExecutor`, waits until
    /// both are parked and suspended, arms the cancellation of the `cancelled` follower for the enqueue that resuming
    /// the `delivered` one causes, runs `publish`, and reports what each follower read and where the cancellation ran:
    /// `delivered=[n] cancelled=[] in=publishing parked=board.cancelled` when it ran inside the publication while the
    /// cancelled follower was still parked.
    static func run<Value: Sendable>(
        delivered: TrackedStream<Value>, cancelled: TrackedStream<Value>, count: @escaping @Sendable (Value) -> Int64,
        publish: () -> Void
    ) async -> String {
        let activity = Activity.tracked()
        let executor = HookedTaskExecutor()
        let deliveredFollower = activity.root("board.delivered") {
            await withTaskExecutorPreference(executor) {
                var counts: [Int64] = []
                for await value in delivered {
                    counts.append(count(value))
                    break
                }
                return counts
            }
        }
        let cancelledFollower = activity.root("board.cancelled") {
            await withTaskExecutorPreference(executor) {
                var counts: [Int64] = []
                for await value in cancelled {
                    counts.append(count(value))
                }
                return counts
            }
        }
        await activity.quiescent()
        await executor.drained()
        let cancellation = Mutex("in=never")
        executor.onNextEnqueue {
            let parked = (activity.snapshot?.parked ?? []).joined(separator: ",")
            cancellation.withLock { $0 = "in=\(BoardTestPhase.current) parked=\(parked)" }
            cancelledFollower.cancel()
        }
        BoardTestPhase.$current.withValue(.publishing) {
            publish()
        }
        let deliveredCounts = await deliveredFollower.value
        let cancelledCounts = await cancelledFollower.value
        return "delivered=\(deliveredCounts) cancelled=\(cancelledCounts) \(cancellation.withLock { $0 })"
    }
}

/// Whether the calling code runs inside the board publication, as a task-local of the publishing task: the armed
/// action reads it, so it reads `publishing` only when it runs synchronously inside the publisher's call, on the
/// publishing thread, and not on the executor's queue or after the publication returned.
enum BoardTestPhase: Sendable {
    /// Outside the publication.
    case outside
    /// `recordReceived` or `recordTransfer` is running in this task.
    case publishing

    /// The phase of the calling task.
    @TaskLocal static var current = BoardTestPhase.outside
}
