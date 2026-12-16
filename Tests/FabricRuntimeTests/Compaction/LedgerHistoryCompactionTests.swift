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
    /// A forgotten room has 50 messages, 50 notification records and 17 entries kept for search
    /// by an older build. The last ten history records share a chunk with ten search entries.
    /// Neither store touches the other room.
    @Test func forgottenRoomHistoryGoesAfterItsEventsAtMostAChunkBoundAtATime() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let forgotten = try RoomId("!gone:example.org")
        let kept = try RoomId("!kept:example.org")
        try await store.join(forgotten)
        try await store.join(kept)
        try await store.history(50, prefix: "x", in: forgotten)
        try await store.history(15, prefix: "k", in: kept)
        let legacy = try (0..<17).map { try EventId("$legacy\($0)") }
        let stays = try EventId("$stays")
        try await store.write { txn throws(StoreFailure) in
            let nid = try txn.intern(forgotten)
            for event in legacy {
                try SearchKeptRows.keep(event, room: nid, version: [1], in: &txn)
            }
            try SearchKeptRows.keep(stays, room: try txn.intern(kept), version: [2], in: &txn)
        }
        let recordsBefore = try await store.historyRecords(in: forgotten)
        try await store.forget(forgotten)

        // Act
        let outcomes = try await store.drain(store.job(policy: try Self.policy(budget: 1 << 40, periodCommits: 20_000)))

        // Assert
        #expect(recordsBefore == 50)
        #expect(outcomes.prefix(8).map(\.processed) == [17, 20, 13, 0, 20, 20, 20, 7])
        let remaining = try await store.read { snapshot throws(StoreFailure) in
            try (legacy + [stays]).filter { event throws(StoreFailure) in try SearchKeptRows.fact(of: event, in: snapshot) != nil }
        }
        #expect(remaining == [stays])
        #expect(try await store.historyRecords(in: forgotten) == 0)
        #expect(try await store.historyRecords(in: kept) == 15)
        #expect(try await store.count(.messages, in: forgotten) == 0)
        await store.release()
    }

    /// A store of 50 notify records is compacted once under chunks of 20 rows and a 4,000,000-byte budget, which pays
    /// for 5 records of each kind: the pruning phase deletes the oldest 45 in chunks of 20, 20 and 5 and keeps the
    /// newest 5; the same store under a budget that pays for 5,000 keeps them all.
    @Test func compactionTrimsTheHistoryToItsShareOfTheStoreLimit() async throws {
        // Arrange
        let small = try await CompactionStore.make(named: "small")
        let large = try await CompactionStore.make(named: "large")
        let room = try RoomId("!busy:example.org")
        for store in [small, large] {
            try await store.join(room)
            try await store.history(50, prefix: "x", in: room)
        }

        // Act
        let smallOutcomes = try await small.drain(small.job(policy: try Self.policy(budget: 4_000_000, periodCommits: 1)))
        try await large.drain(large.job(policy: try Self.policy(budget: 4_000_000_000, periodCommits: 1)))

        // Assert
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
        try await read { snapshot throws(StoreFailure) in try snapshot.query(HistoryProbe.ofRoom, room.rawValue).first ?? 0 }
    }

    /// The event IDs of every history record, oldest first.
    func historyEvents() async throws -> [String] {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(HistoryEventsProbe.all, NoBindings()) }
    }
}

/// Counts a room's history records.
enum HistoryProbe: StoreQuery, NotifyStatement {
    /// One room.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT count(*) FROM notify_history WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)"
    }
}

/// Reads every history record's event ID.
enum HistoryEventsProbe: StoreQuery, NotifyStatement {
    /// Oldest first.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT event_id FROM notify_history ORDER BY origin_ts, record_id" }
}
