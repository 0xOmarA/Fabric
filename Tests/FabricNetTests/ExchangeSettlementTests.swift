import FabricAPI
import FabricCore
@testable import FabricNet
import FabricTestTime
import Synchronization
import Testing

/// How an exchange the transport completes hands its outcome over (backbone 3.7; PN 4.4 `settle`): its waiting callers,
/// and the slot waiter its release grants, count busy before it leaves the in-flight table, where the count a manual
/// host's `settle {untilExchanges}` awaits falls, and once completed it takes no new caller, so a caller sent on before
/// the table has dropped it starts an exchange of its own.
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

    /// An exchange whose every caller has left completes while another task waits for its slot (authentication takes
    /// one slot at a time): the waiter the release grants already counts busy, and is no longer parked, when the
    /// exchange leaves the table, so the in-flight count never falls while it is still parked behind the slot. The
    /// release resumes the waiter at once, so without a hold it could take its grant and end on another thread before
    /// the removal reads the activity; after its grant it waits on an untracked stream the test opens only after the
    /// completion, so at the removal it is either resumed but not yet scheduled or held there, and both states count
    /// as running and not parked.
    @Test func slotWaiterBehindAnExchangeWithNoCallerCountsBusyWhenTheExchangeLeavesTheTable() async throws {
        // Arrange
        let time = ManualTimeSource()
        let gate = RateClassGate()
        let key = SlotKey(scope: .anonymous(try HomeserverURL(validating: "https://hs.fabric.test")), rateClass: .authentication)
        let grant = try await gate.acquire(key, priority: .userInitiated)
        let atRemoval = Mutex<[ActivitySnapshot?]>([])
        let exchange = try Self.exchange(on: time) { finished in
            RequestCoordinator.settle(finished, returning: grant, to: gate) { _ in
                atRemoval.withLock { $0.append(time.activity.snapshot) }
            }
        }
        exchange.detach(exchange.attach())
        let (holding, hold) = AsyncStream<Void>.makeStream()
        let waiter = time.activity.throwingRoot("test.slotWaiter") {
            let granted = try await gate.acquire(key, priority: .userInitiated)
            for await _ in holding {
                break
            }
            return granted
        }
        await time.settle()
        let parked = time.activity.snapshot

        // Act
        exchange.transportFinished(.cancelled(.started))
        hold.yield()
        let granted = try await waiter.value
        gate.release(granted)
        let removal = atRemoval.withLock { $0 }

        // Assert
        #expect(exchange.attachedCallers == 0)
        #expect(parked?.parked == ["test.slotWaiter"])
        #expect(removal.map { $0?.running } == [["test.slotWaiter"]])
        #expect(removal.map { $0?.parked } == [[]])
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
            breaker: .homeserverOnly, bound: ResponseBounds.bound(profile: .standard, destination: .memory, download: nil))
        return Exchange(id: 1, facts: facts, clock: clock, board: TransferProgressBoard(clock: clock), settled: settled)
    }
}
