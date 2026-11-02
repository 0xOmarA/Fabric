import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Testing

/// `ProcessRuntime.apply(_:)` and the coordinator's ownership plan (agent access 2.3, 2.4, CR-W12-59): the scope decides
/// which accounts the process acquires, and a plan that leaves an owned account out, or changes how its owner posts,
/// yields it with `planChanged` and lets the loops re-read, without restarting the runtime.
@Suite(.scratchDirectory)
struct OwnershipPlanTests {
    /// Under `.only([a])` the process owns `a` and leaves `b` waiting `outOfScope`, never acquiring it; moving the scope to
    /// `.only([b])` with the silent profile yields `a` with `planChanged` (it then waits `outOfScope`) and acquires `b`,
    /// whose owner is composed silent; the same scope posting as usual yields `b` with `planChanged` and acquires it again
    /// composed standard.
    @Test func planScopesAcquisitionAndYieldsWhatItChanges() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(role: .app, suspending: ManualClock(), continuous: ManualClock())
        let first = try await unit.signIn()
        let second = try await unit.signIn()
        for account in [first, second] {
            try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        }
        let runtime = try unit.processRuntime()
        let recordFirst = OwnershipRecorder(runtime.coordinator, account: first.key)
        let recordSecond = OwnershipRecorder(runtime.coordinator, account: second.key)
        await runtime.apply(OwnershipPlan(scope: .only([first.key]), posting: .standard))
        let running = Task { await runtime.run() }
        await recordFirst.waitForOwning()
        await recordSecond.waitFor { $0 == .observing(.blocked(.outOfScope)) || $0.isOwning }
        let secondBefore = recordSecond.history

        // Act
        await runtime.apply(OwnershipPlan(scope: .only([second.key]), posting: .silent))
        await recordSecond.waitForOwning()
        await recordFirst.waitFor { $0 == .observing(.blocked(.outOfScope)) }
        let silentPosting = await runtime.coordinator.runtime(of: second.key)?.composedPosting
        let firstOwned = await runtime.coordinator.runtime(of: first.key)
        await runtime.apply(OwnershipPlan(scope: .only([second.key]), posting: .standard))
        await recordSecond.waitForOwning(times: 2)
        let standardPosting = await runtime.coordinator.runtime(of: second.key)?.composedPosting
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(!secondBefore.contains { $0.isOwning || $0 == .acquiring })
        #expect(recordFirst.history.contains(.yielding(.planChanged)))
        #expect(firstOwned == nil)
        #expect(silentPosting == .silent)
        #expect(recordSecond.history.contains(.yielding(.planChanged)))
        #expect(standardPosting == .standard)
    }
}
