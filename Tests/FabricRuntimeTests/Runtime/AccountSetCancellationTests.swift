import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The process runtime's account loop ends with its task (backbone 3.7). Every wait of the loop returns at once in a
/// cancelled task, so a loop that did not stop would read the account set again and again without waiting: on
/// 2026-11-13 a capability app that could not quit was abandoned with its task cancelled, its folder was deleted with
/// its test, and its loop logged "the registry could not be read" 299,648 times in two minutes.
@Suite(.scratchDirectory)
struct AccountSetCancellationTests {
    /// The registry cannot be read (the file vanished under its connection, `io(6922)`); the runtime has read it once and
    /// waits out its backoff. Its task is cancelled: `run()` returns, having read the account set at most once more,
    /// rather than reading it again and again (three more reads stop the test).
    @Test func aCancelledRuntimeStopsReadingTheAccountSetAndReturns() async throws {
        // Arrange
        let time = ManualTimeSource()
        let faults = AccountSetFaults()
        faults.fail(with: .store(.io(code: 6922)))
        let unit = try await RuntimeUnit.make(time: time.timeSource, accountSet: .faulted(faults))
        let runtime = try unit.processRuntime()
        let running = time.activity.root("test.run") { await runtime.run() }
        await faults.waitForReads(1)
        await time.settle()
        let readsBeforeTheCancel = faults.reads

        // Act
        running.cancel()
        let ending = await Self.first(running: running, spinning: faults, past: readsBeforeTheCancel + 3)
        if case .spun = ending {
            await runtime.quit(.terminating)
            await running.value
        }
        let readsAfterTheCancel = faults.reads - readsBeforeTheCancel

        // Assert
        #expect(ending == .returned)
        #expect(readsAfterTheCancel <= 1, "reads of the account set after the cancel: \(readsAfterTheCancel)")
    }

    /// Whichever comes first: the runtime's run returning, or the account set read `reads` times in all.
    private static func first(running: Task<Void, Never>, spinning faults: AccountSetFaults, past reads: Int) async -> RunEnding {
        await withTaskGroup(of: RunEnding.self) { group in
            group.addTask {
                await running.value
                return .returned
            }
            group.addTask {
                await faults.waitForReads(reads)
                return .spun
            }
            let first = await group.next() ?? .returned
            group.cancelAll()
            return first
        }
    }
}

/// How a cancelled runtime's run ended in the test.
private enum RunEnding: Equatable {
    /// `run()` returned.
    case returned
    /// The account set was read three more times first.
    case spun
}
