import FabricE2EE
import FabricStore
import FabricSync
import Synchronization

/// A plaintext source that forwards to the test payloads and counts how many payloads it served, so a test can
/// see how many encrypted events a projection decided candidacy for.
final class CountingPlaintexts: EventPlaintextSource {
    private let payloads: TestPlaintexts
    /// The reads so far.
    private let reads = Mutex(0)

    /// A counter over `payloads`.
    init(forwardingTo payloads: TestPlaintexts) {
        self.payloads = payloads
    }

    func plaintext<Store: ReadableTransaction & ~Copyable>(of event: EventNid, in store: borrowing Store) throws(StoreFailure) -> EventPlaintext {
        reads.withLock { $0 += 1 }
        return try payloads.plaintext(of: event, in: store)
    }

    /// The reads so far.
    var count: Int {
        reads.withLock { $0 }
    }
}
