import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The runtime's hooks for the headless role (PN 1.2.4, 1.4; DC 2.6, 5.5): its activity assertions reach the owned
/// account's reconciler passes, its safety pass tells the environment's observer on the pass's own wakeup, and the
/// data migrations it registers run in the agent role in bounded chunks to the end.
@Suite(.scratchDirectory)
struct AgentRuntimeHooksTests {
    /// The safety pass runs once per 5 minutes of awake time, and each run reaches the environment's observer: none
    /// after 299 s, one at 300 s, two at 600 s.
    @Test(.timeLimit(.minutes(1)))
    func eachSafetyPassReachesTheEnvironmentsObserver() async throws {
        // Arrange
        let awake = ManualClock()
        let passes = CountingSafetyPasses()
        let unit = try await RuntimeUnit.make(role: .agent, suspending: awake, safetyPasses: passes)
        let runtime = try unit.processRuntime()
        let running = Task { await runtime.run() }
        await awake.waitForSleepers(1)

        // Act
        awake.advance(by: ProcessRuntime.safetyInterval - .seconds(1))
        let beforeInterval = passes.count
        awake.advance(by: .seconds(1))
        await passes.waitFor(1)
        await awake.waitForSleepers(1)
        awake.advance(by: ProcessRuntime.safetyInterval)
        await passes.waitFor(2)
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(beforeInterval == 0)
        #expect(passes.count == 2)
    }

    /// Two migrations with one identifier are refused, as the catalog refuses them.
    @Test func setRefusesTwoMigrationsWithOneIdentifier() throws {
        // Arrange
        let log = ChunkLog()
        let migrations = [CountingMigration(total: 1, chunk: 1, log: log), CountingMigration(total: 2, chunk: 1, log: log)]

        // Act
        let refusal = #expect(throws: DataMigrationCatalogError.self) { try DataMigrationSet(migrations) }

        // Assert
        #expect(refusal == .duplicateJob(CountingMigration.id))
        #expect(DataMigrationSet.current.identifiers.isEmpty)
    }
}

extension RuntimeUnit {
    /// Runs `body` in one fenced write of `account`'s store, as an earlier owner would have: the first sync's
    /// `initialized` lifecycle (the agent owns only initialized stores), or the start of a data migration as the schema
    /// step naming it would write it.
    func writeAsOwner(of account: AccountKey, _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void) async throws {
        let store = StoreLocation(root: paths, account: account)
        let lease = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: custodian.sealingKey(for: account), feed: ChangeFeed())
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context, body)
        await writer.release()
    }
}
