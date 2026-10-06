package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricWork

/// `e2ee.prune` (EI 1.34, `anyOwner`): the bounded removal of what EI keeps only for a while, in chunks under the
/// 50 ms budget of deferred jobs (backbone 6.6):
///
/// - published one-time keys beyond the newest 1,000 (`PreKeyRetention`, EI 1.13): servers may hold many, and a
///   private half is kept only while its public key might still be claimed;
/// - `olm_seen` digests recorded more than 100,000 commits ago (`OlmSeenStore.retentionCommits`, EI 1.16): a
///   to-device message re-delivered after that long is not a crash replay;
/// - verification flows that ended more than a day before the homeserver's time (EI 1.24): readers list only the
///   flows of the last day, and a flow past its deadline was already ended `done(.timedOut)` by
///   `VerificationDeadlines`, so nothing waits on them.
///
/// The job has no marks: each chunk reads what is due from a snapshot, so the drain runs it on acquisition and at
/// every safety pass, and it reports `drained` when nothing is due.
///
/// ```swift
/// try jobs.register(E2EEPruneJob(own: me, clock: homeserverClock))
/// ```
package struct E2EEPruneJob: DeferredJob {
    /// `e2ee.prune`.
    package static let name = JobName("e2ee.prune")
    /// Either role: the agent prunes the stores it owns too (EI 1.34).
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Housekeeping, after everything a user can see.
    package static let priority = JobPriority.low
    /// The most `olm_seen` rows one chunk deletes.
    package static let olmSeenChunk: Int64 = 2_000
    /// How long an ended verification flow is kept after its deadline, on the homeserver's clock.
    package static let flowRetention: Duration = .seconds(86_400)

    /// The account's user, whose `trust` scope flow writes mark.
    private let own: UserId
    /// The homeserver's clock.
    private let clock: any HomeserverClock

    /// A job for `own`'s store, reading the homeserver's time from `clock`.
    package init(own: UserId, clock: any HomeserverClock) {
        self.own = own
        self.clock = clock
    }

    /// What is due now, from one snapshot.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<PrunePlan> {
        var work: Set<PruneWork> = []
        let published = try snapshot.query(PublishedOneTimeKeysQuery.count, NoBindings()).first ?? 0
        if published > PreKeyRetention.publishedOneTimeKeyLimit {
            work.insert(.oneTimeKeys)
        }
        let commit = try snapshot.storeMeta().commitSeq.value
        let seenCutoff = commit - OlmSeenStore.retentionCommits
        if seenCutoff > 0, (try snapshot.query(OldSeenDigestsQuery.count, seenCutoff).first ?? 0) > 0 {
            work.insert(.olmSeen(before: seenCutoff))
        }
        if case .known(let now) = clock.now() {
            let cutoff = now.advanced(by: .zero - Self.flowRetention)
            if (try snapshot.query(EndedFlowsQuery.count, cutoff.milliseconds).first ?? 0) > 0 {
                work.insert(.flows(endedBefore: cutoff))
            }
        }
        return work.isEmpty ? .drained : .chunk(PrunePlan(work: work))
    }

    /// Nothing happens off the writer.
    package func compute(_ plan: PrunePlan) async throws(JobFailure) -> PrunePlan {
        plan
    }

    /// Deletes one chunk of what the plan found due.
    package func commit(_ plan: PrunePlan, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        var processed = 0
        for item in plan.work {
            switch item {
            case .oneTimeKeys:
                try PreKeyRetention.pruneOneTimeKeys(in: &txn)
                processed += 1
            case .olmSeen(let before):
                try txn.execute(OldSeenDigestsPrune.chunk, Parameters(before, Self.olmSeenChunk), effect: .bookkeeping)
                processed += 1
            case .flows(let endedBefore):
                try txn.execute(EndedFlowsPrune.prune, endedBefore.milliseconds, effect: .changes([.trust: [.user(own)]]))
                processed += 1
            }
        }
        return processed == 0 ? .drained : .progressed(processed: processed)
    }
}

/// What one prune chunk removes.
package struct PrunePlan: Sendable, Equatable {
    /// The kinds of rows due.
    package let work: Set<PruneWork>
}

/// One kind of row due for removal.
package enum PruneWork: Sendable, Hashable {
    /// Published one-time keys beyond the retention.
    case oneTimeKeys
    /// `olm_seen` digests recorded before this commit.
    case olmSeen(before: Int64)
    /// Verification flows that ended before this instant.
    case flows(endedBefore: ServerInstant)
}

/// The number of published one-time keys.
enum PublishedOneTimeKeysQuery: StoreQuery {
    /// The count.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL; kind 1 is a one-time key, state 3 published.
    var sql: StaticString { "SELECT count(*) FROM prekey WHERE kind = 1 AND state = 3" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The number of `olm_seen` digests recorded before a commit.
enum OldSeenDigestsQuery: StoreQuery {
    /// The count.
    case count

    /// The cutoff commit.
    typealias Bindings = Int64
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM olm_seen WHERE seen_seq < ?" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Deletes one chunk of old `olm_seen` digests.
enum OldSeenDigestsPrune: StoreStatement {
    /// The bounded delete.
    case chunk

    /// The cutoff commit and the chunk size.
    typealias Bindings = Parameters<Int64, Int64>

    /// The SQL.
    var sql: StaticString { "DELETE FROM olm_seen WHERE digest IN (SELECT digest FROM olm_seen WHERE seen_seq < ? LIMIT ?)" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The number of verification flows that ended before an instant.
enum EndedFlowsQuery: StoreQuery {
    /// The count.
    case count

    /// The cutoff in homeserver milliseconds.
    typealias Bindings = Int64
    /// The count.
    typealias Row = Int64

    /// The SQL; a flow with an outcome is terminal.
    var sql: StaticString { "SELECT count(*) FROM verification_flow WHERE outcome IS NOT NULL AND expires_at < ?" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Deletes the verification flows that ended before an instant.
enum EndedFlowsPrune: StoreStatement {
    /// The delete.
    case prune

    /// The cutoff in homeserver milliseconds.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "DELETE FROM verification_flow WHERE outcome IS NOT NULL AND expires_at < ?" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
