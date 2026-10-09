import FabricCore
import FabricStore
import Synchronization

/// A projection over `trust` that records the `now` of every job transaction that changed trust rows, so a test sees
/// the instant the verification deadline timer began its commit (backbone 3.7, CR-W6-4) without that instant being
/// stored anywhere.
final class TrustCommitProbe: Projection {
    /// `TrustCommitProbe`.
    static let name = ProjectionName("TrustCommitProbe")
    /// The last stage, so it runs after every change of the transaction.
    static let stage = ProjectionStage.deferredMarks
    /// Verification flows and the rest of `trust`.
    static let inputs: Set<InputKind> = [.trust]
    /// Search coverage, which nothing in the deadline unit's store produces or reads.
    static let output = InputKind.searchCoverage

    /// The recorded beginnings by job.
    private let log = Mutex<[TrustJobBeginning]>([])

    /// A probe with nothing recorded.
    init() {}

    /// The `now` of every transaction of `job` that changed trust rows, in commit order.
    func beginnings(of job: JobName) -> [ContinuousClock.Instant] {
        log.withLock { $0.filter { $0.job == job }.map(\.now) }
    }

    /// Records the transaction's `now` when the transaction is a job's.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .job(let job, _) = txn.origin else {
            return
        }
        let beginning = TrustJobBeginning(job: job, now: txn.context.now)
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
private struct TrustJobBeginning: Sendable {
    /// The job.
    let job: JobName
    /// The transaction's `now`.
    let now: ContinuousClock.Instant
}
