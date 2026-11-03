import FabricAPI
import FabricCore
@testable import FabricNet
import FabricTestTime
import Synchronization
import Testing

/// How an exchange the transport completes hands its outcome over (backbone 3.7; PN 4.4 `settle`): its waiting callers
/// count busy before it leaves the in-flight table, where the count a manual host's `settle {untilExchanges}` awaits
/// falls, and once completed it takes no new caller, so a caller sent on before the table has dropped it starts an
/// exchange of its own.
struct ExchangeSettlementTests {
    /// The caller parked on `net.exchange` already counts busy, and is no longer parked, when the exchange's `settled`
    /// runs (the coordinator's table removal), and receives the outcome after it.
    @Test func waitingCallerCountsBusyWhenTheExchangeLeavesTheTable() async throws {
        // Arrange
        let time = ManualTimeSource()
        let atRemoval = Mutex<[ActivitySnapshot?]>([])
        let exchange = try Self.exchange(on: time) { _ in
            atRemoval.withLock { $0.append(time.activity.snapshot) }
        }
        let ticket = exchange.attach()
        let caller = time.activity.root("test.caller") { () -> CallerOutcome in
            await exchange.outcome(for: ticket)
        }
        await time.settle()
        let parked = time.activity.snapshot

        // Act
        exchange.transportFinished(.cancelled(.started))
        let received = await caller.value
        let removal = atRemoval.withLock { $0 }

        // Assert
        #expect(parked?.external == ["net.exchange"])
        #expect(removal.map { $0?.running } == [["test.caller"]])
        #expect(removal.map { $0?.external } == [[]])
        #expect(received.duty == .records)
    }

    /// An exchange the transport completed refuses a joiner, which a single-flight read finds only while the table
    /// still lists it, so the joiner never inherits a response that came before its read.
    @Test func completedExchangeRefusesAJoiner() async throws {
        // Arrange
        let time = ManualTimeSource()
        let exchange = try Self.exchange(on: time) { _ in }
        let ticket = exchange.attach()

        // Act
        let beforeCompletion = exchange.join()
        exchange.transportFinished(.cancelled(.started))
        let afterCompletion = exchange.join()

        // Assert
        #expect(beforeCompletion == ticket + 1)
        #expect(afterCompletion == nil)
    }

    /// A read of `/versions` on `time`'s clock, running `settled` once completed.
    static func exchange(on time: ManualTimeSource, settled: @escaping @Sendable (Exchange) -> Void) throws -> Exchange {
        let clock = OpenedClock.continuous(of: time.timeSource)
        let facts = ExchangeFacts(
            scope: .anonymous(try HomeserverURL(validating: "https://hs.fabric.test")), operation: .getVersions, rateClass: .authentication,
            effect: .read, profile: .standard, epoch: .initial, trace: RequestTrace(id: .random(), attempt: 1), transfer: nil,
            breaker: .homeserverOnly)
        return Exchange(id: 1, facts: facts, clock: clock, board: TransferProgressBoard(clock: clock), settled: settled)
    }
}
