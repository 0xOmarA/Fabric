package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricWork
internal import os
internal import Synchronization

/// The `compaction` job (DC 5.5, DC 16): bounded growth of the account store, run by whichever process owns the
/// account (`anyOwner`), so the always-on agent keeps the store bounded even when the app rarely starts (S7).
///
/// A run starts only when `CompactionTrigger` says so: every `periodCommits` commits, when the store's live bytes
/// exceed the budget (and have grown 5% past the size a run that could not get under it left), or when a forgotten
/// room waits. The trigger reads no clock, so nothing ever starts a run on a timer and an idle agent is never woken
/// for one (backbone 9.1). A run then goes through its phases, one chunk per transaction under the 50 ms budget of job
/// chunks:
///
/// 1. forgotten rooms: their events, timeline, search and relation rows (`ForgottenRooms`);
/// 2. pruning: old negative `event_fetch` rows, hierarchy pages of spaces no longer joined (`StoragePruning`), then
///    the participants' rows kept by count beyond their share of the budget in force (PN's history records and
///    suppressed rings, `EvictionParticipant.budgetTrimmed`);
/// 3. eviction, while the store is over budget: whole pages of rooms not opened recently, oldest-touched first
///    (`RoomEviction`), encrypted rooms too unless the user keeps all encrypted history;
/// 4. interning residue: the `event_ref` rows of deleted events that a kept row named when they went, released once
///    nothing names them any more (`InterningResidue`);
/// 5. vacuum: `incremental_vacuum(2000)` while the freelist exceeds 10% of the file;
/// 6. maintenance: one step of each participant (FabricSearch's FTS `merge`);
/// 7. checkpoint: `wal_checkpoint(TRUNCATE)` on a separate connection that never waits (`compute`), then the run's
///    record: the commit it finished at, `checkpointDeferred` when a reader held the log, and
///    `BudgetStanding.overBudget(reached:commit:)` when the store is still over the budget in force (nothing more was
///    evictable), which keeps the budget trigger quiet until the store has grown 5% past that size.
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
            commit: try snapshot.storeMeta().commitSeq.value, record: record, live: try StoreSpace.measure(in: snapshot).live,
            budget: budget(of: record), forgottenRoomsWaiting: try ForgottenRooms.waiting(in: snapshot))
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
            let live = try StoreSpace.measure(in: txn).live
            let finished = try txn.storeMeta().commitSeq.value &+ 1
            let standingAgainstBudget: BudgetStanding = live > budget(of: record) ? .overBudget(reached: live, commit: finished) : .withinBudget
            try CompactionRecord(lastRunCommit: finished, budget: standingAgainstBudget, checkpoint: standing, settings: record.settings)
                .write(in: &txn)
            try reachCrashPoint()
            if case .overBudget(let reached, _) = standingAgainstBudget {
                Log.sync.notice("compaction run ended over budget at \(reached.value, privacy: .public) bytes")
            }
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
        case .eviction:
            return try evictionChunk(progress: &progress, in: &txn)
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

    /// One eviction chunk: the next room, oldest-touched first, that still has an admissible range, while the store
    /// is over budget. A room whose bounded window held none (only held items, gaps or refused ranges) ends the chunk
    /// with its walk's cursor kept, so the next chunk reads on past them instead of giving the room up.
    private func evictionChunk(progress: inout RunProgress, in txn: inout WriteTransaction) throws(StoreFailure) -> ChunkWork {
        let record = try CompactionRecord.read(in: txn)
        let live = try StoreSpace.measure(in: txn).live
        guard live > budget(of: record) else {
            return .finished
        }
        let honoursWaits = policy.honoursWaits(live: live, budget: budget(of: record))
        if !honoursWaits {
            Log.sync.notice("compaction evicts events participants wait for: the store is past its budget's allowance")
        }
        let cutoff: Int64
        switch policy.evictableRooms {
        case .every:
            cutoff = Int64.max
        case .notOpenedWithin(let window):
            guard case .known(let now) = clock.now() else {
                Log.sync.notice("compaction skips eviction: the homeserver's time is not known yet")
                return .finished
            }
            cutoff = now.advanced(by: .zero - window).milliseconds
        }
        let rooms = try txn.query(EvictionRoomsQuery.byTouch, Parameters(cutoff, record.settings.encryptedHistory))
        var examined = 0
        for room in rooms where !progress.exhausted.contains(room.nid) {
            guard examined < Self.roomsPerChunk else {
                return .scanned
            }
            examined += 1
            let eviction = RoomEviction(room: room, account: account, policy: policy, participants: participants, honoursWaits: honoursWaits)
            switch try eviction.run(resuming: progress.walks[room.nid], in: &txn) {
            case .evicted(let summary, let cursor):
                progress.walks[room.nid] = cursor
                return .worked(max(summary.events, 1))
            case .walked(let cursor):
                progress.walks[room.nid] = cursor
                return .scanned
            case .nothingEvictable:
                progress.walks[room.nid] = nil
                progress.exhausted.insert(room.nid)
            }
        }
        return examined > 0 ? .scanned : .finished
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

    /// Rooms one eviction chunk examines at most before it hands the writer back.
    private static let roomsPerChunk = 16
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
    /// Eviction.
    case eviction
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
    /// Rooms with nothing more to evict in this run.
    var exhausted: Set<RoomNid> = []
    /// Where each room's eviction walk reads on in its next chunk (DC 16: held items never stop the walk); a room
    /// without an entry is walked from its oldest end.
    var walks: [RoomNid: EvictionCursor] = [:]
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

/// The rooms eviction may touch, oldest-touched first: never opened, then by the newest opening, then by the last
/// stream activity.
enum EvictionRoomsQuery: StoreQuery {
    /// Rooms not opened after a cutoff, encrypted ones only when encrypted history is evictable.
    case byTouch

    /// The cutoff in homeserver milliseconds and the encrypted-history setting.
    typealias Bindings = Parameters<Int64, EncryptedHistoryRetention>
    /// A room.
    typealias Row = EvictionRoom

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, m.room_nid FROM room_meta AS m
        JOIN room_ref AS r ON r.room_nid = m.room_nid
        LEFT JOIN room_opened AS o ON o.room_nid = m.room_nid
        LEFT JOIN room_encryption AS e ON e.room_nid = m.room_nid
        WHERE (o.opened_ms IS NULL OR o.opened_ms <= ?1) AND (?2 = 1 OR e.state IS NULL OR e.state <> 2)
        ORDER BY o.opened_ms IS NOT NULL, o.opened_ms, m.last_stream_commit, m.room_nid
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

extension EvictionRoom: SQLRowDecodable {
    /// Decodes `room_id, room_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            id = try RoomId(try row.text(0))
            nid = try RoomNid(try row.int64(1))
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}
