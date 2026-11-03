import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// Lease-scoped teardown checked by weak references (PN 1.15, MP14; PN-S28): the census sees every owner component
/// while the lease runs, sees each one gone once the lease ended, and its safety-pass audit names a component that
/// outlived its lease once, after one pass of grace.
@Suite(.scratchDirectory)
struct LeaseCensusTests {
    /// While the agent owns the account every owner component is alive; once the runtime quit the lease is ended and
    /// none of them is left.
    @Test func everyOwnerComponentIsAliveWhileOwnedAndGoneOnceTheLeaseEnds() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)

        // Act
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        let owning = unit.environment.census.snapshot()
        let alive = Set(owning.flatMap(\.alive))
        await runtime.quit(.terminating)
        await running.value
        let ended = unit.environment.census.snapshot()

        // Assert
        #expect(owning.map(\.standing) == [.current])
        #expect(alive.isSuperset(of: ["accountRuntime", "writer", "reconciler", "ledgerDeadlines", "importer", "watchdog"]))
        #expect(ended.map(\.standing) == [.ended])
        #expect(ended.first?.alive == [])
    }

    /// A yield followed by a new acquisition (a handover and back): by the time the second lease owns the account the
    /// first lease's components are all gone, so the census (which drops an ended lease once nothing of it lives) lists
    /// the second lease alone; a first lease with a live component would still be listed.
    @Test func aYieldAndReacquisitionLeavesOnlyTheNewLeaseInTheCensus() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        let first = unit.environment.census.snapshot()

        // Act
        await runtime.coordinator.yield(account.key, reason: .requested)
        await recorder.waitFor { state in
            if case .owning(let generation) = state, first.allSatisfy({ generation > $0.generation }) {
                return true
            }
            return false
        }
        let afterHandover = unit.environment.census.snapshot()
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(first.count == 1)
        #expect(afterHandover.count == 1)
        #expect(afterHandover.first?.standing == .current)
        #expect(afterHandover.first.map { lease in first.allSatisfy { lease.generation > $0.generation } } == true)
        #expect(afterHandover.first?.alive.contains("reconciler") == true)
    }

    /// An account runtime kept past its lease (a leak) is reported by the second audit after the lease ended, once,
    /// naming the runtime; the first audit is the grace pass and a later one does not repeat the report.
    @Test func aRuntimeKeptPastItsLeaseIsReportedOnceAfterOneGraceAudit() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        let leaked = await runtime.coordinator.ownedRuntimes()
        await runtime.quit(.terminating)
        await running.value

        // Act
        let grace = unit.environment.census.audit()
        let reported = unit.environment.census.audit()
        let repeated = unit.environment.census.audit()
        let stillListed = unit.environment.census.snapshot()

        // Assert
        #expect(leaked.count == 1)
        #expect(grace.isEmpty)
        #expect(reported.map(\.account) == [account.key])
        #expect(reported.first?.alive.contains("accountRuntime") == true)
        #expect(repeated.isEmpty)
        #expect(stillListed.map(\.standing) == [.ended])
    }
}
