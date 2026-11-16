import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// A yield that arrives while the process is still starting to own an account (B-7, PN 1.3.2): between its stage check
/// under the lock and its runtime's start there is no runtime to tear down, and the yield used to be dropped, so the
/// runtime then owned an account that was signing out, kept syncing, and the logout journal's wipe waited for its lock
/// for good. The start is held at the coordinator's read of the account's agent grants, the last await before the
/// runtime starts, while the account enters `loggingOut`, the yield comes and the wipe asks for the lease. The test waits
/// for the wipe itself (its hand-over ends after the runtime's teardown, which closes files outside the clock's count);
/// without the fix it never returns, and the test runner's stall report ends the test and names it.
@Suite(.serialized, .scratchDirectory)
struct YieldDuringStartTests {
    /// The yield is kept and applied once the runtime exists: it tears down, hands its held lock to the waiting wipe, and
    /// the wipe gets the lease without a second open.
    @Test func aYieldThatLandsWhileTheRuntimeStartsTearsItDownAndTheWipeGetsTheLock() async throws {
        // Arrange
        let time = ManualTimeSource()
        let gate = GrantGate()
        let unit = try await RuntimeUnit.make(time: time.timeSource, grantPresence: gate)
        let account = try await unit.signIn()
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        let since = gate.arrived.generation
        let running = time.activity.root("test.coordinator") { await coordinator.run(account) }
        await gate.arrived.wait(since: since)
        let heldAtStart = gate.arrivals
        try await unit.beginLogout(account.key)
        await coordinator.yield(account.key, reason: .loggingOut)
        let leased = Mutex<WipeLeaseOrigin?>(nil)
        let refused = Mutex<WipeLeaseFailure?>(nil)
        let wipe = time.activity.root("test.wipe") {
            do throws(WipeLeaseFailure) {
                let lease = try await coordinator.acquireForWipe(account.key)
                leased.withLock { $0 = (lease as? CoordinatorWipeLease)?.origin }
                await lease.release()
            } catch {
                refused.withLock { $0 = error }
            }
        }
        await time.settle()
        let stillStarting = await coordinator.state(of: account.key)

        // Act
        gate.open()
        await wipe.value
        let origin = leased.withLock { $0 }
        let refusal = refused.withLock { $0 }
        await coordinator.yieldAll(.terminating)
        await running.value

        // Assert
        #expect(stillStarting == .acquiring)
        #expect(heldAtStart == 1, "\(heldAtStart) grant reads were held when the account entered loggingOut; history \(recorder.history)")
        #expect(origin == .ownLockHandedOver, "the wipe did not get the lock: \(String(describing: origin)), refused \(String(describing: refusal)); history \(recorder.history)")
    }

    /// The same yield with no wipe asking: once the runtime exists it is torn down for the logout at once, never left
    /// owning (and syncing) an account that is signing out.
    @Test func aYieldThatLandsWhileTheRuntimeStartsIsAppliedWithoutAWipe() async throws {
        // Arrange
        let (time, gate, unit, account, coordinator, running) = try await Self.heldAtStart()
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        try await unit.beginLogout(account.key)
        await coordinator.yield(account.key, reason: .loggingOut)

        // Act
        gate.open()
        await recorder.waitForOwning()
        await time.settle()
        let state = await coordinator.state(of: account.key)
        await coordinator.yieldAll(.terminating)
        await running.value

        // Assert
        #expect(!state.isOwning, "the runtime started and kept owning a signing-out account: \(state)")
    }

    /// The process's ownership plan leaves the account out while its runtime starts (agent access's scope): once the
    /// runtime exists it yields for the plan, as an owned account the new plan leaves out does.
    @Test func aPlanThatLeavesTheAccountOutWhileItsRuntimeStartsEndsTheLease() async throws {
        // Arrange
        let (time, gate, _, account, coordinator, running) = try await Self.heldAtStart()
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        await coordinator.apply(OwnershipPlan(scope: .only([]), posting: .standard))

        // Act
        gate.open()
        await recorder.waitForOwning()
        await time.settle()
        let state = await coordinator.state(of: account.key)
        await coordinator.yieldAll(.terminating)
        await running.value

        // Assert
        #expect(!state.isOwning, "the runtime started and kept owning an account the plan leaves out: \(state)")
    }

    /// A coordinator of a signed-in app whose acquisition waits at its read of the account's agent grants, inside the
    /// start window, and the run of its loop.
    private static func heldAtStart() async throws -> (ManualTimeSource, GrantGate, RuntimeUnit, RegisteredAccount, OwnershipCoordinator, Task<Void, Never>) {
        let time = ManualTimeSource()
        let gate = GrantGate()
        let unit = try await RuntimeUnit.make(time: time.timeSource, grantPresence: gate)
        let account = try await unit.signIn()
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let since = gate.arrived.generation
        let running = time.activity.root("test.coordinator") { await coordinator.run(account) }
        await gate.arrived.wait(since: since)
        return (time, gate, unit, account, coordinator, running)
    }
}

/// The account's agent grants as a gate: the first read waits, as a tracked wait of the caller, until `open()`;
/// every read answers that nothing is recorded.
private final class GrantGate: AgentGrantPresence {
    /// Whether it opened, the reads so far and the parked reader.
    private let state = Mutex(GrantGateState())
    /// Notified at every read that reaches the gate.
    let arrived = WakeSignal()

    /// A closed gate.
    init() {}

    /// How many reads reached the gate.
    var arrivals: Int {
        state.withLock { $0.arrivals }
    }

    /// Lets every parked and later read through.
    func open() {
        let waiters = state.withLock { state -> [TrackedResumer<Void, Never>] in
            state.open = true
            defer { state.waiters = [] }
            return state.waiters
        }
        waiters.forEach { $0.resume(returning: ()) }
    }

    /// Waits while the gate is closed, then answers `off`.
    func journal(for account: AccountKey) async -> ArrivalRecordingState {
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            let pass = state.withLock { state -> Bool in
                state.arrivals += 1
                guard state.open else {
                    state.waiters.append(resumer)
                    return false
                }
                return true
            }
            arrived.notify()
            if pass {
                resumer.resume(returning: ())
            }
        }
        return .off
    }
}

/// A `GrantGate`'s state.
private struct GrantGateState {
    /// Whether it opened.
    var open = false
    /// The reads so far.
    var arrivals = 0
    /// The parked reads.
    var waiters: [TrackedResumer<Void, Never>] = []
}
