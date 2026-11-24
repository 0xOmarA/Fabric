package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricWork
internal import os
internal import Synchronization

/// The `compaction` job (DC 5.5, DC 16): bounded growth of the account store, run by whichever process owns the
/// account (`anyOwner`), so the always-on agent keeps the store bounded even when the app rarely starts (S7).
///
/// A run starts only when `CompactionTrigger` says so: every `periodCommits` commits, or when a forgotten room waits.
/// It never removes a message because the store grew (owner 2026-11-23: "messages should not be pruned"; the
/// eviction of DC 16 is gone): every message stays on this Mac and stays searchable; only the person's own Forget
/// deletes a conversation's history. The trigger reads no clock, so nothing ever starts a run on a timer and an idle agent is never woken
/// for one (backbone 9.1). A run then goes through its phases, one chunk per transaction under the 50 ms budget of job
/// chunks:
///
/// 1. forgotten rooms: their events, timeline, search and relation rows (`ForgottenRooms`);
/// 2. pruning: old negative `event_fetch` rows, hierarchy pages of spaces no longer joined (`StoragePruning`), then
///    the participants' rows kept by count beyond their share of the budget in force (PN's history records and
///    suppressed rings, `EvictionParticipant.budgetTrimmed`);
/// 3. interning residue: the `event_ref` rows of deleted events that a kept row named when they went, released once
///    nothing names them any more (`InterningResidue`);
/// 4. vacuum: `incremental_vacuum(2000)` while the freelist exceeds 10% of the file;
/// 5. maintenance: one step of each participant (FabricSearch's FTS `merge`);
/// 6. checkpoint: `wal_checkpoint(TRUNCATE)` on a separate connection that never waits (`compute`), then the run's
///    record: the commit it finished at and `checkpointDeferred` when a reader held the log.
///
/// Where a run stands lives in memory only: every phase re-reads what is left from the store, so a run cut short by a
/// crash or a handover simply starts again when the trigger next fires, and the trigger still fires because the
/// record of the unfinished run was never written. A chunk is one transaction, so a crash at any point leaves either
/// the whole chunk or none of it (`compaction.chunk` crash point).
///
/// ```swift
/// try jobs.register(CompactionJob(account: me, participants: participants, clock: homeserverClock, policy: .standard,
///                                 checkpointer: WALCheckpointer(store: location, profile: profile)))
/// ```
package struct CompactionJob: DeferredJob {
    /// `compaction`.
    package static let name = JobName("compaction")
    /// Either role: the agent compacts too.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Level 5.
    package static let priority = JobPriority.low

    /// The account, whose read position bounds eviction.
    private let account: UserId
    /// The targets whose rows follow evicted and forgotten events.
    private let participants: [any EvictionParticipant]
    /// The homeserver's clock, against which room openings are compared.
    private let clock: any HomeserverClock
    /// The rules.
    private let policy: CompactionPolicy
    /// Runs the WAL checkpoint.
    private let checkpointer: any CompactionCheckpointer
    /// Where the current run stands.
    private let run: CompactionRunBox

    /// A job for `account`'s store.
    package init(
        account: UserId, participants: [any EvictionParticipant], clock: any HomeserverClock, policy: CompactionPolicy,
        checkpointer: any CompactionCheckpointer
    ) {
        self.account = account
        self.participants = participants
        self.clock = clock
        self.policy = policy
        self.checkpointer = checkpointer
        run = CompactionRunBox()
    }

    /// Whether a run is under way; when none is, whether the trigger starts one now.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<CompactionPlan> {
        if let phase = run.phase {
            return .chunk(phase == .checkpoint ? .checkpoint : .phases)
        }
        let record = try CompactionRecord.read(in: snapshot)
        let inputs = CompactionTriggerInputs(
            commit: try snapshot.storeMeta().commitSeq.value, record: record, forgottenRoomsWaiting: try ForgottenRooms.waiting(in: snapshot))
        guard case .start(let reasons) = CompactionTrigger.decide(inputs, policy: policy) else {
            return .drained
        }
        Log.sync.info("compaction run starts (\(reasons.count, privacy: .public) reasons)")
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
            let record = try CompactionRecord.read(in: txn)
            let finished = try txn.storeMeta().commitSeq.value &+ 1
            try CompactionRecord(lastRunCommit: finished, budget: .withinBudget, checkpoint: standing, settings: record.settings).write(in: &txn)
            try reachCrashPoint()
            run.finish()
            return .progressed(processed: 1)
        }
    }

    /// The budget in force for `record`.
    private func budget(of record: CompactionRecord) -> StoreBytes {
        switch policy.budget {
        case .stored: record.settings.budget
        case .fixed(let bytes): bytes
        }
    }

    /// One chunk of `phase`.
    private func perform(_ phase: CompactionPhase, progress: inout RunProgress, in txn: inout WriteTransaction) throws(StoreFailure) -> ChunkWork {
        switch phase {
        case .forgottenRooms:
            return try ForgottenRooms.deleteChunk(rows: policy.rowsPerChunk, participants: participants, scan: &progress.forgotten, in: &txn)
        case .pruning:
            let pruned = try StoragePruning.pruneChunk(commit: try txn.storeMeta().commitSeq.value, policy: policy, in: &txn)
            guard case .finished = pruned else {
                return pruned
            }
            return try budgetTrimChunk(in: &txn)
        case .interningResidue:
            return try InterningResidue.releaseChunk(
                limit: policy.rowsPerChunk, after: &progress.residueCursor, participants: participants, in: &txn)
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
        case .maintenance:
            guard !progress.maintained else {
                return .finished
            }
            progress.maintained = true
            var worked = false
            for participant in participants where try participant.maintenanceStep(in: &txn) == .worked {
                worked = true
            }
            return worked ? .worked(1) : .finished
        case .checkpoint:
            return .finished
        }
    }

    /// One chunk of the participants' trim to the budget in force, the chunk's row bound shared among them; finished
    /// once none deletes anything.
    private func budgetTrimChunk(in txn: inout WriteTransaction) throws(StoreFailure) -> ChunkWork {
        let budget = budget(of: try CompactionRecord.read(in: txn))
        var deleted = 0
        for participant in participants {
            let left = policy.rowsPerChunk &- deleted
            guard left > 0 else {
                break
            }
            deleted &+= min(max(try participant.budgetTrimmed(BudgetTrimChunk(budget: budget, limit: left), in: &txn), 0), left)
        }
        return deleted > 0 ? .worked(deleted) : .finished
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
    /// Forgotten rooms.
    case forgottenRooms
    /// Pruning.
    case pruning
    /// Interning residue.
    case interningResidue
    /// Free pages.
    case vacuum
    /// Participants' maintenance.
    case maintenance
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
    /// Whether the maintenance step ran.
    var maintained = false
    /// The last interning-residue mark this run looked at and kept, absent before the phase's first chunk.
    var residueCursor: [UInt8]?
}

/// Where the current run stands, shared by the job's chunks (the drain calls them one at a time).
final class CompactionRunBox: Sendable {
    /// The state.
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
