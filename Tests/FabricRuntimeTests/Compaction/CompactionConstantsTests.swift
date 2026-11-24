import FabricCore
import FabricStore
import FabricSync
import Testing

/// The compaction job's production numbers, and its trigger: commit counts and forgotten rooms only, never the store's
/// size (owner 2026-11-23: Fabric never removes a message because the store grew).
struct CompactionConstantsTests {
    /// DC 5.5: the budget is the stored setting (only notification history's share), a run starts every 20,000 commits,
    /// a chunk deletes at most 500 rows, a negative fetch record is pruned after 100,000 commits, and a live sync batch
    /// records a page boundary at most every 100 items.
    @Test func productionPolicyHoldsItsNumbers() {
        // Arrange
        let policy = CompactionPolicy.standard

        // Act
        let spacing = PageBoundarySpacing.standard.items

        // Assert
        #expect(policy.budget == .stored)
        #expect(policy.periodCommits == 20_000)
        #expect(policy.rowsPerChunk == 500)
        #expect(policy.negativeFetchCommits == 100_000)
        #expect(spacing == 100)
    }

    /// The store's size starts no run, however far past the old 4 GB limit it is, even after a record of an old run that
    /// ended over it; 19,999 commits since the last run start nothing while 20,000 start one, and a forgotten room
    /// starts one at once. Fails if any size made the job run (the old trigger started an eviction past 4 GB).
    @Test func noStoreSizeStartsARun() throws {
        // Arrange
        let within = CompactionRecord.initial
        let stopped = CompactionRecord(
            lastRunCommit: 0, budget: .overBudget(reached: try StoreBytes(4_100_000_000), commit: 0), checkpoint: .current, settings: .defaults)
        let cases: [(record: CompactionRecord, commit: Int64, forgotten: Bool, expected: CompactionDecision)] = [
            (within, 1, false, .notDue),
            (stopped, 1, false, .notDue),
            (within, 19_999, false, .notDue),
            (stopped, 20_000, false, .start([.commits])),
            (within, 1, true, .start([.forgottenRooms])),
        ]

        // Act
        let decisions = cases.map { item in
            CompactionTrigger.decide(
                CompactionTriggerInputs(commit: item.commit, record: item.record, forgottenRoomsWaiting: item.forgotten), policy: .standard)
        }

        // Assert
        #expect(decisions == cases.map(\.expected))
    }
}
