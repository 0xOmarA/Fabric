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
        let job = NotifyPruneJob(retainedDecisions: retainedDecisions, retainedCommits: retainedCommits)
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
}
