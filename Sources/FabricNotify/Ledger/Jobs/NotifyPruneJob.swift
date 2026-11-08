internal import FabricCore
package import FabricStore
package import FabricWork

/// The ledger's retention (PN 1.7.1, job `notify.prune`, owner only, 50 ms chunks), on one clock, `decision_seq`, so
/// no row an identifier depends on can be pruned before the presented rows that carry the identifier
/// (R3-NOTIFICATIONS-03):
///
/// | Rows | Pruned when |
/// |------|-------------|
/// | presented rows in a terminal state | their `decision_seq` is more than 10,000 decisions old |
/// | alerts of kinds `verificationRequest` and `responseNotSent` | in the chunk that prunes the presented row of their current identifier, once withdrawn or dismissed |
/// | summaries and quarantine alerts | never: their generation counter must never be reused |
/// | terminal candidates | placed more than 10,000 commits ago (candidate identifiers use event nids, never reused) |
/// | ended rings | once their invite's candidate is pruned |
/// | history records (`notify_history`) | beyond the newest 5,000 of their kind by the event's time (CR-W7-19) |
/// | suppressed-ring rows (`notify_ring_ignored`) | beyond the newest 2,000 invites (CR-W7-21) |
///
/// The history and the suppressed rings are counted, not aged: neither is derived from a presented row, and the
/// Mentions list and the timeline's annotations keep their newest rows however long the account was idle. These counts
/// are those of the default store budget (`LedgerRetention.counted`); the compaction job's pruning phase trims both
/// further to a smaller budget's share (`LedgerRetention.under`, DC 16 "Store budget").
///
/// Every input is in the same power-safe store, so no prune can outrun a cursor kept elsewhere.
///
/// ```swift
/// try jobs.register(NotifyPruneJob())
/// ```
package struct NotifyPruneJob: DeferredJob {
    /// `notify.prune`.
    package static let name = JobName("notify.prune")
    /// Either role: pruning is bounded and keeps the agent's store small.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Level 5.
    package static let priority = JobPriority.low

    /// Decisions a terminal presented row is kept for.
    private let retainedDecisions: Int64
    /// Commits a terminal candidate is kept for.
    private let retainedCommits: Int64
    /// Rows of each table one chunk deletes at most.
    private let chunkRows: Int64
    /// History records of each kind kept.
    private let retainedRecords: Int64
    /// Suppressed-ring rows kept.
    private let retainedIgnoredRings: Int64

    /// A prune with PN 1.7.1's retention; tests lower the windows and counts.
    package init(
        retainedDecisions: Int64 = 10_000, retainedCommits: Int64 = 10_000, chunkRows: Int64 = 500,
        retainedRecords: Int64 = LedgerRetention.counted.recordsPerKind,
        retainedIgnoredRings: Int64 = LedgerRetention.counted.ignoredRings
    ) {
        self.retainedDecisions = retainedDecisions
        self.retainedCommits = retainedCommits
        self.chunkRows = chunkRows
        self.retainedRecords = retainedRecords
        self.retainedIgnoredRings = retainedIgnoredRings
    }

    /// The windows and the chunk size this prune keeps and deletes by, read by tests to pin PN 1.7.1's defaults
    /// without running a prune of 20,000 decisions; it decides nothing.
    package var windows: PruneWindows {
        PruneWindows(decisions: retainedDecisions, commits: retainedCommits, chunkRows: chunkRows)
    }

    /// The bounds of the next chunk, when anything is old enough.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<PruneBounds> {
        let nextDecision = try snapshot.query(PruneStateQuery.nextDecision, NoBindings()).first ?? 1
        let commit = try snapshot.query(PruneStateQuery.commit, NoBindings()).first ?? 0
        let bounds = PruneBounds(decisionBelow: nextDecision &- retainedDecisions, commitAtMost: commit &- retainedCommits)
        let presented = try snapshot.query(PrunePresentedQuery.terminal, Parameters(bounds.decisionBelow, Int64(1)))
        let candidates = try snapshot.query(PruneCandidatesQuery.terminal, Parameters(bounds.commitAtMost, Int64(1)))
        var counted = false
        for kind in HistoryKind.allCases where !(try snapshot.query(HistoryExcessQuery.beyond, Parameters(kind, retainedRecords))).isEmpty {
            counted = true
        }
        if !(try snapshot.query(IgnoredRingExcessQuery.beyond, retainedIgnoredRings)).isEmpty {
            counted = true
        }
        return presented.isEmpty && candidates.isEmpty && !counted ? .drained : .chunk(bounds)
    }

    /// Nothing to compute.
    package func compute(_ plan: PruneBounds) async throws(JobFailure) -> PruneBounds {
        plan
    }

    /// Deletes one chunk of each kind of row.
    package func commit(_ output: PruneBounds, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        var processed = 0
        let alerts = try txn.query(PruneAlertsQuery.ended, NoBindings())
        for identifier in try txn.query(PrunePresentedQuery.terminal, Parameters(output.decisionBelow, chunkRows)) {
            try txn.execute(PrunePresentedDelete.row, identifier, effect: .bookkeeping)
            processed += 1
            guard let parsed = try? NotificationIdentifier(identifier), let parts = try? parsed.parts, case .alert(let kind, let digest, let generation) = parts.subject,
                kind != .quarantinedActivity
            else {
                continue
            }
            for alert in alerts where alert.generation == generation && AlertKeyDigest(of: alert.key) == digest {
                try txn.execute(PruneAlertDelete.row, alert.key.bytes, effect: .bookkeeping)
            }
        }
        for candidate in try txn.query(PruneCandidatesQuery.terminal, Parameters(output.commitAtMost, chunkRows)) {
            try txn.execute(PruneCandidateDelete.row, Parameters(candidate.room, candidate.subject), effect: .bookkeeping)
            processed += 1
        }
        try txn.execute(PruneRingsDelete.orphaned, NoBindings(), effect: .bookkeeping)
        for kind in HistoryKind.allCases {
            for record in try txn.query(HistoryPruneQuery.oldest, Parameters(kind, retainedRecords, chunkRows)) {
                try txn.execute(HistoryDelete.row, record, effect: .bookkeeping)
                processed &+= 1
            }
        }
        for invite in try txn.query(IgnoredRingPruneQuery.oldest, Parameters(retainedIgnoredRings, chunkRows)) {
            try txn.execute(IgnoredRingDelete.row, invite, effect: .bookkeeping)
            processed &+= 1
        }
        return processed == 0 ? .drained : .progressed(processed: processed)
    }
}

/// The retention of a `NotifyPruneJob` (PN 1.7.1): a terminal presented row is kept while its `decision_seq` is within
/// `decisions` of the next one, a terminal candidate while it was placed within `commits` commits of the last one, and
/// one chunk deletes at most `chunkRows` rows of each table.
package struct PruneWindows: Sendable, Equatable {
    /// Decisions a terminal presented row is kept for.
    package let decisions: Int64
    /// Commits a terminal candidate is kept for.
    package let commits: Int64
    /// Rows of each table one chunk deletes at most.
    package let chunkRows: Int64

    /// Windows from their parts.
    package init(decisions: Int64, commits: Int64, chunkRows: Int64) {
        self.decisions = decisions
        self.commits = commits
        self.chunkRows = chunkRows
    }
}

/// The bounds of one prune chunk.
package struct PruneBounds: Sendable, Equatable {
    /// Terminal presented rows with a smaller `decision_seq` are pruned.
    package let decisionBelow: Int64
    /// Terminal candidates placed at or before this commit are pruned.
    package let commitAtMost: Int64
}

/// Reads the prune's clocks.
enum PruneStateQuery: StoreQuery {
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

/// Reads terminal presented rows old enough to prune.
enum PrunePresentedQuery: StoreQuery {
    /// Below a decision, at most a count.
    case terminal

    /// Decision bound and limit.
    typealias Bindings = Parameters<Int64, Int64>
    /// The identifier.
    typealias Row = String

    /// The SQL; served by `notify_presented_terminal`.
    var sql: StaticString {
        "SELECT identifier FROM notify_presented WHERE state IN (3, 4, 5) AND decision_seq < ?1 ORDER BY decision_seq LIMIT ?2"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// One terminal candidate's key.
struct PrunedCandidate: Sendable, SQLRowDecodable {
    /// The room.
    let room: Int64
    /// The subject.
    let subject: Int64

    /// Decodes `room_nid, subject_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.int64(0)
        subject = try row.int64(1)
    }
}

/// Reads terminal candidates old enough to prune.
enum PruneCandidatesQuery: StoreQuery {
    /// At or before a commit, at most a count.
    case terminal

    /// Commit bound and limit.
    typealias Bindings = Parameters<Int64, Int64>
    /// The key.
    typealias Row = PrunedCandidate

    /// The SQL; served by `notify_candidate_terminal`.
    var sql: StaticString {
        "SELECT room_nid, subject_nid FROM notify_candidate WHERE state IN (7, 8) AND arrival_commit <= ?1 ORDER BY arrival_commit LIMIT ?2"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Reads the alerts that may go with their presented row.
enum PruneAlertsQuery: StoreQuery {
    /// Withdrawn or dismissed verification and failed-reply alerts.
    case ended

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = AlertRow

    /// The SQL.
    var sql: StaticString {
        "SELECT alert_key, kind, room_nid, generation, state, shown_at, expires_at FROM notify_alert WHERE kind IN (1, 2) AND state IN (2, 3)"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Deletes a pruned presented row.
enum PrunePresentedDelete: StoreStatement {
    /// By identifier.
    case row

    /// The identifier.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM notify_presented WHERE identifier = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Deletes a pruned alert.
enum PruneAlertDelete: StoreStatement {
    /// By key.
    case row

    /// The key bytes.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "DELETE FROM notify_alert WHERE alert_key = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Deletes one candidate.
enum PruneCandidateDelete: StoreStatement {
    /// By key.
    case row

    /// Room and subject.
    typealias Bindings = Parameters<Int64, Int64>

    /// The SQL.
    var sql: StaticString { "DELETE FROM notify_candidate WHERE room_nid = ?1 AND subject_nid = ?2" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Deletes ended rings whose invite candidate is gone.
enum PruneRingsDelete: StoreStatement {
    /// Every such ring.
    case orphaned

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        DELETE FROM notify_ring WHERE state = 3
          AND NOT EXISTS (SELECT 1 FROM notify_candidate AS c WHERE c.room_nid = notify_ring.room_nid AND c.subject_nid = notify_ring.invite_nid)
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
