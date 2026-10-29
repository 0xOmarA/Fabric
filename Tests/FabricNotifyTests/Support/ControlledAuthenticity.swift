import FabricCore
import FabricE2EE
import FabricNotify
import FabricStore
import Synchronization

/// The authenticity of decrypted events, set per event by the test (EI 1.23's values as `TrustGraph` would give them);
/// an event the test did not set reads as `verified`, and one not decrypted as having none.
final class ControlledAuthenticity: MessageAuthenticitySource {
    /// The values by event integer.
    private let values = Mutex<[Int64: MessageAuthenticity]>([:])

    /// No values set.
    init() {}

    /// Makes `event`'s decryption read as `authenticity`.
    func set(_ event: EventNid, _ authenticity: MessageAuthenticity) {
        values.withLock { $0[event.value] = authenticity }
    }

    /// The value set for `event`, `verified` when none was.
    func authenticity(of event: EventNid, sentBy sender: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> MessageAuthenticity? {
        values.withLock { $0[event.value] } ?? .verified
    }
}
