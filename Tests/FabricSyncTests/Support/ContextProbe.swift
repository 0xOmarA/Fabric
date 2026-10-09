import FabricCore
import FabricStore
import Synchronization

/// A projection over every primary input that records the origin and `now` of each transaction it runs in, so a test
/// sees the instant a commit began (backbone 3.7, CR-W6-4) without that instant being stored anywhere.
final class ContextProbe: Projection {
    /// `ContextProbe`.
    static let name = ProjectionName("ContextProbe")
    /// The last stage, so it runs after every change of the transaction.
    static let stage = ProjectionStage.deferredMarks
    /// Every input but its own output.
    static let inputs = Set(InputKind.allCases).subtracting([output])
    /// Search coverage, which nothing else in these fixtures produces or reads.
    static let output = InputKind.searchCoverage

    /// The recorded transactions, in commit order.
    private let log = Mutex<[ProbedBeginning]>([])

    /// A probe with nothing recorded.
    init() {}

    /// The `now` of every pagination-origin transaction it ran in, in commit order.
    func paginationBeginnings() -> [ContinuousClock.Instant] {
        log.withLock { log in
            log.compactMap { beginning in
                guard case .pagination = beginning.origin else {
                    return nil
                }
                return beginning.now
            }
        }
    }

    /// The `now` of every transaction of `job` it ran in, in commit order.
    func jobBeginnings(of job: JobName) -> [ContinuousClock.Instant] {
        log.withLock { log in
            log.compactMap { beginning in
                guard case .job(job, _) = beginning.origin else {
                    return nil
                }
                return beginning.now
            }
        }
    }

    /// Records the transaction's origin and `now`.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        let beginning = ProbedBeginning(origin: txn.origin, now: txn.context.now)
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

/// One recorded transaction.
private struct ProbedBeginning: Sendable {
    /// Why it ran.
    let origin: CommitOrigin
    /// Its `now`.
    let now: ContinuousClock.Instant
}
