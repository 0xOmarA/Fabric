import FabricCore
import FabricNotify
import FabricStore
import FabricWork

/// Quarantines, repairs and the ledger's prune job.
extension LedgerFixture {
    /// Records a quarantined delta of `room` in a sync segment (DC 6.9).
    func quarantine(_ room: RoomId) async throws {
        try await write(LedgerOrigins.live(since: "q\(UInt64.random(in: 0...UInt64.max))")) { txn throws(StoreFailure) in
            try txn.recordQuarantinedDelta(
                .room(room), failure: .constraint(ConstraintName(kind: .storeInvariant, detail: "injected")), raw: .plain(Array("{}".utf8)))
        }
    }

    /// Clears `room`'s quarantine after its repair verified (DC 6.9).
    func repair(_ room: RoomId) async throws {
        try await write(.intent(.random(), .random())) { txn throws(StoreFailure) in
            try txn.clearQuarantine(.room(room))
        }
    }

    /// The room's summary row.
    func summary(_ room: RoomId) async throws -> LedgerSummary? {
        try await read { snapshot throws(StoreFailure) in try LedgerInspection.summary(of: room, in: snapshot) }
    }

    /// The room's quarantine alert.
    func quarantineAlert(_ room: RoomId) async throws -> LedgerAlert? {
        try await read { snapshot throws(StoreFailure) -> LedgerAlert? in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return nil
            }
            return try LedgerInspection.alert(.room(nid), in: snapshot)
        }
    }

    /// Drains `notify.prune` with the given retention.
    func prune(retainedDecisions: Int64, retainedCommits: Int64) async throws {
        try await prune(NotifyPruneJob(retainedDecisions: retainedDecisions, retainedCommits: retainedCommits))
    }

    /// Drains `job` chunk by chunk, each chunk planned on a fresh snapshot as the job runner does.
    func prune(_ job: NotifyPruneJob) async throws {
        while true {
            let planning = try await read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
            guard case .chunk(let plan) = planning else {
                return
            }
            let output = try await job.compute(plan)
            let outcome = try await write(.job(NotifyPruneJob.name, .random())) { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
            if outcome == .drained {
                return
            }
        }
    }

    /// Commits `count` transactions that change nothing, so the store's commit clock advances as other writers'
    /// commits would advance it.
    func idleCommits(_ count: Int) async throws {
        for _ in 0..<count {
            try await write(.commandImport(.random())) { _ throws(StoreFailure) in }
        }
    }

    /// The retention clocks: the next `decision_seq` and the last committed `commit_seq`.
    func clocks() async throws -> LedgerClocks {
        try await read { snapshot throws(StoreFailure) in
            LedgerClocks(
                nextDecision: try snapshot.query(TestClockQuery.nextDecision, NoBindings()).first ?? 1,
                commit: try snapshot.query(TestClockQuery.commit, NoBindings()).first ?? 0)
        }
    }
}

/// The two clocks `notify.prune` measures retention on (PN 1.7.1).
struct LedgerClocks: Sendable {
    /// The next `decision_seq` the ledger hands out.
    let nextDecision: Int64
    /// The store's last `commit_seq`.
    let commit: Int64
}

/// Reads the retention clocks.
enum TestClockQuery: StoreQuery {
    /// `notify_state.next_decision_seq`.
    case nextDecision
    /// `store_meta.commit_seq`.
    case commit

    /// No parameters.
    typealias Bindings = NoBindings
    /// The value.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .nextDecision: "SELECT next_decision_seq FROM notify_state WHERE id = 1"
        case .commit: "SELECT commit_seq FROM store_meta WHERE id = 1"
        }
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
