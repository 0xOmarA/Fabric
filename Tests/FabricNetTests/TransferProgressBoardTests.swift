import FabricAPI
import FabricCore
@testable import FabricNet
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// `TransferProgressBoard`: a follower cancelled while the board is delivering a value to another follower
/// unsubscribes without blocking the publisher. The delivered follower prefers `HookedTaskExecutor`, whose
/// armed action cancels the other follower from inside the publisher's `yield`; a board that yields while
/// holding its lock takes that lock again from `onTermination` and the child process dies, which is the
/// deadlock that hung the integration suite (a URLSession thread yielding under the board lock while a
/// cancelled task's `onTermination` waited for it) in its deterministic form.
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
            let executor = HookedTaskExecutor()
            let deliveredStream = board.receivedBytes(of: delivered.id)
            let cancelledStream = board.receivedBytes(of: .random())
            let deliveredFollower = Task(executorPreference: executor) {
                var totals: [Int] = []
                for await bytes in deliveredStream {
                    totals.append(bytes.total)
                    break
                }
                return totals
            }
            let cancelledFollower = Task(executorPreference: executor) {
                var totals: [Int] = []
                for await bytes in cancelledStream {
                    totals.append(bytes.total)
                }
                return totals
            }
            await executor.drained()
            let publishing = Mutex(BoardTestPhase.arranging)
            let cancelledIn = Mutex<BoardTestPhase?>(nil)
            executor.onNextEnqueue {
                cancelledIn.withLock { $0 = publishing.withLock { $0 } }
                cancelledFollower.cancel()
            }
            publishing.withLock { $0 = .publishing }
            board.recordReceived(total, trace: delivered, publication: .final)
            publishing.withLock { $0 = .published }
            let deliveredTotals = await deliveredFollower.value
            let cancelledTotals = await cancelledFollower.value
            print("delivered=\(deliveredTotals) cancelled=\(cancelledTotals) in=\(cancelledIn.withLock { $0 }.map { "\($0)" } ?? "never")")
        }

        // Assert
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        #expect(output.contains("delivered=[\(total)] cancelled=[] in=publishing"))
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
            let executor = HookedTaskExecutor()
            let deliveredStream = board.progress(of: delivered)
            let cancelledStream = board.progress(of: TransferID(owner: "cancelled", part: .original))
            let deliveredFollower = Task(executorPreference: executor) {
                var values: [Int64] = []
                for await progress in deliveredStream {
                    values.append(progress.completedBytes)
                    break
                }
                return values
            }
            let cancelledFollower = Task(executorPreference: executor) {
                var values: [Int64] = []
                for await progress in cancelledStream {
                    values.append(progress.completedBytes)
                }
                return values
            }
            await executor.drained()
            let publishing = Mutex(BoardTestPhase.arranging)
            let cancelledIn = Mutex<BoardTestPhase?>(nil)
            executor.onNextEnqueue {
                cancelledIn.withLock { $0 = publishing.withLock { $0 } }
                cancelledFollower.cancel()
            }
            publishing.withLock { $0 = .publishing }
            board.recordTransfer(
                TransferProgress(completedBytes: completed, totalBytes: .known(completed)), of: delivered, publication: .final)
            publishing.withLock { $0 = .published }
            let deliveredValues = await deliveredFollower.value
            let cancelledValues = await cancelledFollower.value
            print("delivered=\(deliveredValues) cancelled=\(cancelledValues) in=\(cancelledIn.withLock { $0 }.map { "\($0)" } ?? "never")")
        }

        // Assert
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        #expect(output.contains("delivered=[\(completed)] cancelled=[] in=publishing"))
    }
}

/// Where a board test's child process is when the armed action runs, so a test proves the cancellation
/// happened inside the publication and not before or after it.
enum BoardTestPhase: Sendable {
    /// Followers are being set up.
    case arranging
    /// `recordReceived` or `recordTransfer` is running.
    case publishing
    /// The publication returned.
    case published
}
