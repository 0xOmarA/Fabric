import FabricCore
import FabricStore
import Synchronization

/// A projection over the ledger's output that records the `now` of every job transaction that changed ledger rows,
/// so a test sees the instant a runtime job (the ledger's deadlines, the reconciler's records) began its commit
/// (backbone 3.7, CR-W6-4) without that instant being stored anywhere.
final class JobCommitProbe: Projection {
    /// `JobCommitProbe`.
    static let name = ProjectionName("JobCommitProbe")
    /// After the ledger's cross-room stage, so the ledger's own marks reach it.
    static let stage = ProjectionStage.deferredMarks
    /// The ledger's output.
    static let inputs: Set<InputKind> = [.notificationLedger]
    /// Search coverage, which nothing in the poster fixture produces or reads.
    static let output = InputKind.searchCoverage

    /// The recorded beginnings by job.
    private let log = Mutex<[JobBeginning]>([])

    /// A probe with nothing recorded.
    init() {}

    /// The `now` of every transaction of `job` that changed ledger rows, in commit order.
    func beginnings(of job: JobName) -> [ContinuousClock.Instant] {
        log.withLock { $0.filter { $0.job == job }.map(\.now) }
    }

    /// Records the transaction's `now` when the transaction is a job's.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .job(let job, _) = txn.origin else {
            return
        }
        let beginning = JobBeginning(job: job, now: txn.context.now)
        log.withLock { $0.append(beginning) }
    }

    /// Nothing is derived.
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {}

    /// An empty digest.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }

    /// An empty digest.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
}

/// One recorded job transaction.
private struct JobBeginning: Sendable {
    /// The job.
    let job: JobName
    /// The transaction's `now`.
    let now: ContinuousClock.Instant
}
