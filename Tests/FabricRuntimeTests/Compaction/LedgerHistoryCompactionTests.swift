import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// The notification history (PN 1.7.1 `notify_history`, CR-W7-19) under the compaction job the runtime registers: a
/// forgotten room's records go after its events, at most a chunk's row bound at a time (DC 16 "Forgotten rooms", Law
/// 11, DC 17), and the records are trimmed to the share of the budget in force (DC 16 "Store budget").
@Suite(.scratchDirectory)
struct LedgerHistoryCompactionTests {
    @Test func forgottenRoomHistoryGoesAfterItsEventsAtMostAChunkBoundAtATime() async throws {
        let store = try await CompactionStore.make()
        let forgotten = try RoomId("!gone:example.org")
        let kept = try RoomId("!kept:example.org")
        try await store.join(forgotten)
        try await store.join(kept)
        try await store.history(50, prefix: "x", in: forgotten)
        try await store.history(15, prefix: "k", in: kept)
        let recordsBefore = try await store.historyRecords(in: forgotten)
        try await store.forget(forgotten)

        let outcomes = try await store.drain(store.job(policy: try Self.policy(budget: 1 << 40, periodCommits: 20_000)))

        #expect(recordsBefore == 50)
        #expect(outcomes.prefix(7).map(\.processed) == [17, 20, 13, 0, 20, 20, 10])
        #expect(try await store.historyRecords(in: forgotten) == 0)
        #expect(try await store.historyRecords(in: kept) == 15)
        #expect(try await store.count(.messages, in: forgotten) == 0)
        await store.release()
    }

    /// A store of 50 notify records is compacted once under chunks of 20 rows and a 4,000,000-byte budget, which pays
    /// for 5 records of each kind: the pruning phase deletes the oldest 45 in chunks of 20, 20 and 5 and keeps the
    /// newest 5; the same store under a budget that pays for 5,000 keeps them all.
    @Test func compactionTrimsTheHistoryToItsShareOfTheStoreLimit() async throws {
        let small = try await CompactionStore.make(named: "small")
        let large = try await CompactionStore.make(named: "large")
        let room = try RoomId("!busy:example.org")
        for store in [small, large] {
            try await store.join(room)
            try await store.history(50, prefix: "x", in: room)
        }

        try await small.write { txn throws(StoreFailure) in
            try txn.execute(earlierSettings, NoBindings(), effect: .bookkeeping)
        }
        let policy = CompactionPolicy(budget: .stored, periodCommits: 1, rowsPerChunk: 20, negativeFetchCommits: 100_000)
        let smallOutcomes = try await small.drain(small.job(policy: policy))
        try await large.drain(large.job(policy: policy))
        let preserved = try await small.read { snapshot throws(StoreFailure) in
            try snapshot.query(settingsAfterCompaction, NoBindings()).first
        }
        #expect(preserved == 1)

        #expect(Array(smallOutcomes.prefix(3)).map(\.processed) == [20, 20, 5])
        #expect(try await small.historyEvents() == (45..<50).map { "$x\($0)" })
        #expect(try await large.historyRecords(in: room) == 50)
        await small.release()
        await large.release()
    }

    /// Production's rules with `budget`, chunks of 20 rows, a run due every `periodCommits` commits, and no event
    /// evictable (5,000 kept).
    static func policy(budget: Int64, periodCommits: Int64) throws -> CompactionPolicy {
        CompactionPolicy(budget: .fixed(try StoreBytes(budget)), periodCommits: periodCommits, rowsPerChunk: 20, negativeFetchCommits: 100_000)
    }
}

// A pre-existing small budget still controls notification history. Compaction preserves the
// account's settings even though the message-retention switch is no longer offered.
private let earlierSettings: some StoreStatement<NoBindings> = SyncModule.statement(
    """
    INSERT INTO compaction_state (id, last_run_commit, over_budget_bytes, over_budget_commit, checkpoint, budget_bytes, encrypted_history)
    VALUES (1, 0, 4000001, 0, 1, 4000000, 2)
    """
)

private let settingsAfterCompaction: some StoreQuery<NoBindings, Int64> = SyncModule.query(
    """
    SELECT 1 FROM compaction_state WHERE id = 1 AND last_run_commit > 0 AND over_budget_bytes IS NULL
        AND over_budget_commit IS NULL AND encrypted_history = 2 AND budget_bytes = 4000000
    """
)

extension JobOutcome {
    /// The rows a chunk reported, zero for any other outcome.
    var processed: Int {
        if case .progressed(let processed) = self {
            return processed
        }
        return 0
    }
}

/// The history reads of these tests.
extension CompactionStore {
    /// The history records of `room`, of either kind.
    func historyRecords(in room: RoomId) async throws -> Int64 {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(historyProbe, room.rawValue).first ?? 0 }
    }

    /// The event IDs of every history record, oldest first.
    func historyEvents() async throws -> [String] {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(historyEventsProbe, NoBindings()) }
    }
}

/// Counts a room's history records.
/// Binds the room ID.
private let historyProbe: some StoreQuery<String, Int64> = NotifyModule.query(
    "SELECT count(*) FROM notify_history WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)"
)

/// Reads every history record's event ID.
/// Oldest first.
private let historyEventsProbe: some StoreQuery<NoBindings, String> = NotifyModule.query(
    "SELECT event_id FROM notify_history ORDER BY origin_ts, record_id"
)
