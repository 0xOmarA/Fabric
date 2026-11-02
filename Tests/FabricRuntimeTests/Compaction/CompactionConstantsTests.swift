import FabricCore
import FabricStore
import FabricSync
import Testing

/// DC 16's production numbers and the store-limit trigger at production size. The compaction tests run at lowered
/// policies and page spacing so that a few dozen events show each rule; these tests pin the numbers production uses and
/// check the trigger's arithmetic at the 4 GB default with a store measured by a fake `StoreSpace`, which no test could
/// fill for real.
struct CompactionConstantsTests {
    /// DC 16 and DC 5.5: the newest 5,000 events of a room are kept, rooms not opened for 30 days are evictable, the
    /// budget is the user's stored setting (4 GB by default, encrypted history evictable), a run starts every 20,000
    /// commits, a chunk evicts at most 200 events or deletes at most 500 rows, a negative fetch record is pruned after
    /// 100,000 commits, and a live sync batch records a page boundary at most every 100 items.
    @Test func productionPolicyHoldsTheNumbersOfDC16() {
        // Arrange
        let policy = CompactionPolicy.standard

        // Act
        let spacing = PageBoundarySpacing.standard.items
        let settings = StorageSettings.defaults

        // Assert
        #expect(policy.keptNewestEvents == 5_000)
        #expect(policy.evictableRooms == .notOpenedWithin(.seconds(30 * 86_400)))
        #expect(policy.budget == .stored)
        #expect(policy.periodCommits == 20_000)
        #expect(policy.eventsPerChunk == 200)
        #expect(policy.rowsPerChunk == 500)
        #expect(policy.negativeFetchCommits == 100_000)
        #expect(spacing == 100)
        #expect(settings.budget.value == 4_000_000_000)
        #expect(settings.encryptedHistory == .evictable)
    }

    /// The trigger under the production policy and the 4 GB default, the store measured in 1,000-byte pages: live bytes
    /// exactly at the limit start nothing and one page past it start a run; a file over the limit whose free pages
    /// bring its live bytes under it starts nothing (free pages are already released space); after a run that ended
    /// over the limit at 4.1 GB, a store one page short of 5% past that size starts nothing and one at exactly 5% past
    /// starts a run again; a size near the largest count never retriggers on an overflowing 5%; and 19,999 commits
    /// since the last run start nothing while 20,000 start one, whatever the size.
    @Test func fourGigabyteLimitStartsARunPastItAndAgainOnlyFivePercentPastWhereARunStopped() throws {
        // Arrange
        let limit = StorageSettings.defaults.budget
        let within = CompactionRecord.initial
        let stopped = CompactionRecord(
            lastRunCommit: 0, budget: .overBudget(reached: try StoreBytes(4_100_000_000), commit: 0), checkpoint: .current,
            settings: .defaults)
        let huge = CompactionRecord(
            lastRunCommit: 0, budget: .overBudget(reached: try StoreBytes(Int64.max - 1_000), commit: 0), checkpoint: .current,
            settings: .defaults)
        let cases: [TriggerCase] = [
            TriggerCase(space: StoreSpace(pages: 4_000_000, freePages: 0, pageSize: 1_000), record: within, commit: 1, expected: .notDue),
            TriggerCase(space: StoreSpace(pages: 4_000_001, freePages: 0, pageSize: 1_000), record: within, commit: 1, expected: .start([.overBudget])),
            TriggerCase(space: StoreSpace(pages: 4_200_000, freePages: 300_000, pageSize: 1_000), record: within, commit: 1, expected: .notDue),
            TriggerCase(space: StoreSpace(pages: 4_304_999, freePages: 0, pageSize: 1_000), record: stopped, commit: 1, expected: .notDue),
            TriggerCase(space: StoreSpace(pages: 4_305_000, freePages: 0, pageSize: 1_000), record: stopped, commit: 1, expected: .start([.overBudget])),
            TriggerCase(space: StoreSpace(pages: Int64.max / 1_000, freePages: 0, pageSize: 1_000), record: huge, commit: 1, expected: .notDue),
            TriggerCase(space: StoreSpace(pages: 4_304_999, freePages: 0, pageSize: 1_000), record: stopped, commit: 19_999, expected: .notDue),
            TriggerCase(space: StoreSpace(pages: 4_304_999, freePages: 0, pageSize: 1_000), record: stopped, commit: 20_000, expected: .start([.commits])),
        ]

        // Act
        let decisions = cases.map { item in
            CompactionTrigger.decide(
                CompactionTriggerInputs(commit: item.commit, record: item.record, live: item.space.live, budget: limit, forgottenRoomsWaiting: false),
                policy: .standard)
        }

        // Assert
        #expect(decisions == cases.map(\.expected))
    }
}

/// One measured store and record, and the decision the trigger owes them.
struct TriggerCase: Sendable {
    /// The store's size.
    let space: StoreSpace
    /// The job's record.
    let record: CompactionRecord
    /// `commit_seq` now.
    let commit: Int64
    /// The decision.
    let expected: CompactionDecision
}
