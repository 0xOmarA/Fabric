import FabricCore
import FabricStore
import FabricSync
import Synchronization

/// A plaintext source that forwards to the test payloads and counts how many payloads it served, so a test can
/// see how many encrypted events a projection decided candidacy for.
final class CountingPlaintexts: RelationPlaintextSource {
    /// The payloads.
    private let payloads: TestPlaintexts
    /// The reads so far.
    private let reads = Mutex(0)

    /// A counter over `payloads`.
    init(forwardingTo payloads: TestPlaintexts) {
        self.payloads = payloads
    }

    /// Counts and forwards a transaction's read.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RelationPlaintext {
        reads.withLock { $0 += 1 }
        return try payloads.plaintext(of: event, in: txn)
    }

    /// Counts and forwards a snapshot's read.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RelationPlaintext {
        reads.withLock { $0 += 1 }
        return try payloads.plaintext(of: event, in: snapshot)
    }

    /// The reads so far.
    var count: Int {
        reads.withLock { $0 }
    }
}
