import FabricStore
import Synchronization

/// Storage failures a test kind throws from its next recording transactions, one per transaction, so the
/// engine sees storage trouble after a request was issued (backbone 5.2).
final class StoreFaults: Sendable {
    /// The failures still to throw, in order.
    private let pending: Mutex<[StoreFailure]>

    /// Faults that throw `failures` in order, then nothing.
    init(_ failures: [StoreFailure] = []) {
        pending = Mutex(failures)
    }

    /// The failures not thrown yet.
    var remaining: [StoreFailure] {
        pending.withLock { $0 }
    }

    /// Throws the next failure, if one is left.
    func raiseNext() throws(StoreFailure) {
        if let failure = pending.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
            throw failure
        }
    }
}
