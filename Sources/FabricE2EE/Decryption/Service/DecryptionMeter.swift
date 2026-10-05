internal import Synchronization

/// Counts the Megolm decryptions one decryption service performed (EI 1.33, C74).
///
/// The cold-start budget is a count, not a time: a launch over 5,000 already decrypted events performs zero
/// Megolm decryptions, because payloads are persisted and events that have a row are never decrypted again. The
/// meter makes that count observable to the tests and to FabricBench's `coldStartZeroDecryptions`.
///
/// ```swift
/// let meter = DecryptionMeter()
/// let service = DecryptionService(device: own, creator: creator, sources: sources, meter: meter)
/// #expect(meter.megolmDecryptions == 0)
/// ```
package final class DecryptionMeter: Sendable {
    /// The count behind a lock; decryption runs concurrently across rooms.
    private let decryptions = Mutex(0)

    /// A meter at zero.
    package init() {}

    /// Megolm decryptions performed so far.
    package var megolmDecryptions: Int { decryptions.withLock { $0 } }

    /// Counts one decryption.
    func record() {
        decryptions.withLock { $0 += 1 }
    }
}
