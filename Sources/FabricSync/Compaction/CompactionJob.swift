internal import FabricCore
package import FabricStore
package import FabricWork
internal import os
internal import Synchronization

/// Account maintenance runs in whichever role owns the store. A run starts after `periodCommits`
/// commits or when a forgotten room waits. Time and disk usage never start a run (DC 5.5, 16).
///
/// Work proceeds in bounded chunks. A Forget clears the room's history first. Pruning then clears
/// stale negative lookups, abandoned space pages, and excess notification records. The job reclaims
/// unused event identifiers, vacuums free pages and attempts a
/// nonblocking WAL checkpoint on a separate connection.
///
/// Where a run stands lives in memory only: every phase re-reads what is left from the store, so a run cut short by a
/// crash or a handover simply starts again when the trigger next fires, and the trigger still fires because the
/// record of the unfinished run was never written. A chunk is one transaction, so a crash at any point leaves either
/// the whole chunk or none of it (`compaction.chunk` crash point).
package struct CompactionJob: DeferredJob {
    /// `compaction`.
    package static let name = JobName("compaction")
    /// Either role: the agent compacts too.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Level 5.
    package static let priority = JobPriority.low

    /// Cross-module operations ordered by the runtime.
    private let services: any CompactionServices
    /// The rules.
    private let policy: CompactionPolicy
    /// Runs the WAL checkpoint.
    private let checkpointer: any CompactionCheckpointer
    /// Where the current run stands.
    private let run: CompactionRunBox

    /// A job bound to the current account store.
    package init(services: any CompactionServices, policy: CompactionPolicy, checkpointer: any CompactionCheckpointer) {
        self.services = services
        self.policy = policy
        self.checkpointer = checkpointer
        run = CompactionRunBox()
    }

    /// Whether a run is under way; when none is, whether the trigger starts one now.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<CompactionPlan> {
        if let phase = run.phase {
            return .chunk(phase == .checkpoint ? .checkpoint : .phases)
        }
        let lastRun = try snapshot.query(lastRunQuery, NoBindings()).first ?? 0
        let elapsed = try snapshot.storeMeta().commitSeq.value &- lastRun
        if elapsed < policy.periodCommits {
            guard try ForgottenRooms.waiting(in: snapshot) else { return .drained }
        }
        run.start()
        return .chunk(.phases)
    }

    /// Runs the WAL checkpoint for the run's last chunk; the other chunks have nothing to do off the writer.
    package func compute(_ plan: CompactionPlan) async throws(JobFailure) -> CompactionOutput {
        switch plan {
        case .phases:
            return .phases
        case .checkpoint:
            do {
                switch try await checkpointer.truncate() {
                case .truncated: return .checkpoint(.current)
                case .deferred: return .checkpoint(.deferred)
                }
            } catch {
                Log.sync.notice("compaction checkpoint deferred: \(error.failureClass(under: .salvageReadOnly).name.rawValue, privacy: .public)")
                return .checkpoint(.deferred)
            }
        }
    }

    /// Applies one chunk of the current phase, moving on through phases that have nothing to do, or ends the run.
    package func commit(_ output: CompactionOutput, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        guard let current = run.phase else {
            return .drained
        }
        switch output {
        case .phases:
            var progress = run.progress
            var phase = current
            while phase != .checkpoint {
                switch try perform(phase, progress: &progress, in: &txn) {
                case .worked(let rows):
                    try reachCrashPoint()
                    run.advance(to: phase, progress: progress)
                    return .progressed(processed: rows)
                case .scanned:
                    try reachCrashPoint()
                    run.advance(to: phase, progress: progress)
                    return .progressed(processed: 0)
                case .finished:
                    phase = phase.next
                }
            }
            try reachCrashPoint()
            run.advance(to: .checkpoint, progress: progress)
            return .progressed(processed: 0)
        case .checkpoint(let standing):
            guard current == .checkpoint else {
                return .discardedStale
            }
            let finished = try txn.storeMeta().commitSeq.value &+ 1
            try txn.execute(recordRun, Parameters(finished, standing, StoreBytes.defaultBudget.value), effect: .bookkeeping)
            try reachCrashPoint()
            run.finish()
            return .progressed(processed: 1)
        }
    }

    /// One chunk of `phase`.
    private func perform(_ phase: CompactionPhase, progress: inout RunProgress, in txn: inout WriteTransaction) throws(StoreFailure) -> ChunkWork {
        switch phase {
        case .forgottenRooms:
            return try ForgottenRooms.deleteChunk(rows: policy.rowsPerChunk, services: services, scan: &progress.forgotten, in: &txn)
        case .pruning:
            let pruned = try StoragePruning.pruneChunk(commit: try txn.storeMeta().commitSeq.value, policy: policy, in: &txn)
            guard case .finished = pruned else {
                return pruned
            }
            return try budgetTrimChunk(in: &txn)
        case .interningResidue:
            return try InterningResidue.releaseChunk(
                limit: policy.rowsPerChunk, after: &progress.residueCursor, services: services, in: &txn)
        case .vacuum:
            let before = try StoreSpace.measure(in: txn)
            guard before.needsVacuum else {
                return .finished
            }
            try StoreSpace.vacuumChunk(in: &txn)
            guard try StoreSpace.measure(in: txn).freePages < before.freePages else {
                Log.sync.notice("compaction vacuum returned no page; the store's auto_vacuum mode does not allow it")
                return .finished
            }
            return .worked(1)
        case .checkpoint:
            return .finished
        }
    }

    /// Only notification history is subject to a storage budget.
    private func budgetTrimChunk(in txn: inout WriteTransaction) throws(StoreFailure) -> ChunkWork {
        let budget: StoreBytes
        switch policy.budget {
        case .fixed(let fixed):
            budget = fixed
        case .stored:
            let bytes = try txn.query(notificationBudget, NoBindings()).first ?? StoreBytes.defaultBudget.value
            guard let stored = try? StoreBytes(bytes), bytes > 0 else {
                throw .corruptRow(RowLocation(module: .sync, column: "compaction_state.budget_bytes", defect: .outOfRange))
            }
            budget = stored
        }
        let deleted = try services.trimHistory(budget: budget, limit: policy.rowsPerChunk, in: &txn)
        return deleted > 0 ? .worked(min(deleted, policy.rowsPerChunk)) : .finished
    }

    /// Reaches `compaction.chunk(k)` at the end of the `k`-th chunk, before its commit: an armed `fail` rule throws, so
    /// the transaction rolls back whole, which is what a crash before `COMMIT` leaves (DC 16 crash test).
    private func reachCrashPoint() throws(StoreFailure) {
        let point = CrashPoint("compaction.chunk", index: run.nextChunkIndex())
        guard case .fail = point.reach() else {
            return
        }
        throw .constraint(ConstraintName(kind: .storeInvariant, detail: "injected failure at \(point.text)"))
    }
}

/// What the next chunk of a run is.
package enum CompactionPlan: Sendable, Equatable {
    /// A chunk of the in-transaction phases.
    case phases
    /// The WAL checkpoint and the run's record.
    case checkpoint
}

/// What a chunk computed off the writer.
package enum CompactionOutput: Sendable, Equatable {
    /// Nothing: the phases work inside the transaction.
    case phases
    /// How the checkpoint ended.
    case checkpoint(CheckpointStanding)
}

/// The phases of a run, in order.
enum CompactionPhase: Int, Sendable, Comparable, CaseIterable {
    case forgottenRooms
    case pruning
    case interningResidue
    /// Free pages.
    case vacuum
    /// The WAL checkpoint and the record.
    case checkpoint

    /// The phase after this one; the checkpoint is last.
    var next: CompactionPhase {
        CompactionPhase(rawValue: rawValue + 1) ?? .checkpoint
    }

    /// Orders by position in the run.
    static func < (lhs: CompactionPhase, rhs: CompactionPhase) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// What a run has learned so far, which the store does not hold.
struct RunProgress: Sendable, Equatable {
    /// Where the deletion of the forgotten room being deleted stands; absent before its first chunk.
    var forgotten: ForgottenScan?
    /// The last interning-residue mark this run looked at and kept, absent before the phase's first chunk.
    var residueCursor: [UInt8]?
}

/// Where the current run stands, shared by the job's chunks (the drain calls them one at a time).
final class CompactionRunBox: Sendable {
    private let state = Mutex(RunState(phase: nil, progress: RunProgress(), chunks: 0))

    /// No run.
    init() {}

    /// The current phase, absent between runs.
    var phase: CompactionPhase? {
        state.withLock { $0.phase }
    }

    /// The current run's progress.
    var progress: RunProgress {
        state.withLock { $0.progress }
    }

    /// Starts a run at the first phase.
    func start() {
        state.withLock { $0 = RunState(phase: .forgottenRooms, progress: RunProgress(), chunks: $0.chunks) }
    }

    /// Records a committed chunk of `phase`.
    func advance(to phase: CompactionPhase, progress: RunProgress) {
        state.withLock {
            $0.phase = phase
            $0.progress = progress
        }
    }

    /// Ends the run.
    func finish() {
        state.withLock { $0 = RunState(phase: nil, progress: RunProgress(), chunks: $0.chunks) }
    }

    /// The index of the next chunk, for the crash point.
    func nextChunkIndex() -> Int {
        state.withLock { state in
            defer { state.chunks += 1 }
            return state.chunks
        }
    }
}

/// The state behind `CompactionRunBox`.
private struct RunState: Sendable {
    /// The current phase, absent between runs.
    var phase: CompactionPhase?
    /// What the run learned.
    var progress: RunProgress
    /// Chunks committed or attempted by this job instance.
    var chunks: Int
}

/// Runs the compaction job's `wal_checkpoint(TRUNCATE)` (DC 16 "WAL"): FabricStore's `WALCheckpointer` in production.
package protocol CompactionCheckpointer: Sendable {
    /// Checkpoints and truncates the log on a connection of its own that never waits for readers.
    func truncate() async throws(StoreFailure) -> CheckpointOutcome
}

/// FabricStore's checkpointer is the production one: a fresh connection with `busy_timeout = 0`.
extension WALCheckpointer: CompactionCheckpointer {}

private let lastRunQuery: some StoreQuery<NoBindings, Int64> = SyncModule.query(
    "SELECT last_run_commit FROM compaction_state WHERE id = 1"
)

private let notificationBudget: some StoreQuery<NoBindings, Int64> = SyncModule.query(
    "SELECT budget_bytes FROM compaction_state WHERE id = 1"
)

// Retain the on-disk format. A new row uses the historical encrypted_history default of 1.
// An existing account keeps its original flags and budget, which still bounds notification history.
private let recordRun: some StoreStatement<Parameters<Int64, CheckpointStanding, Int64>> = SyncModule.statement(
    """
    INSERT INTO compaction_state (id, last_run_commit, checkpoint, budget_bytes, encrypted_history)
    VALUES (1, ?1, ?2, ?3, 1)
    ON CONFLICT (id) DO UPDATE SET last_run_commit = excluded.last_run_commit, checkpoint = excluded.checkpoint,
        over_budget_bytes = NULL, over_budget_commit = NULL
    """
)
