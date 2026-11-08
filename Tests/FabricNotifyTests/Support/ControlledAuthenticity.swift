import FabricCore
import FabricE2EE
import FabricNotify
import FabricStore
import Synchronization

/// The authenticity of decrypted events, set per event by the test (EI 1.23's values as `TrustGraph` would give them);
/// an event the test did not set reads as `verified`, and one not decrypted as having none. A sender the test marks
/// as awaiting its device list makes each of their `notCrossSigned` events wait for it, as an unanswered `/keys/query`
/// does.
final class ControlledAuthenticity: MessageAuthenticitySource {
    /// The values by event integer.
    private let values = Mutex<[Int64: MessageAuthenticity]>([:])
    /// The senders whose device lists wait for a query.
    private let awaitingLists = Mutex<Set<UserId>>([])
    /// How many times the ledger asked whether an event's sender's list waits.
    private let reads = Mutex(0)

    /// No values set.
    init() {}

    /// How many times the ledger asked whether an event's sender's list waits (`awaitsSenderDevices`), the read that
    /// costs the production source the event's trust evaluation.
    var listReads: Int {
        reads.withLock { $0 }
    }

    /// Makes `event`'s decryption read as `authenticity`.
    func set(_ event: EventNid, _ authenticity: MessageAuthenticity) {
        values.withLock { $0[event.value] = authenticity }
    }

    /// The value set for `event`, `verified` when none was.
    func authenticity(of event: EventNid, sentBy sender: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> MessageAuthenticity? {
        values.withLock { $0[event.value] } ?? .verified
    }

    /// Makes `sender`'s device list wait for a query (`awaiting`) or settled.
    func setListAwaitingQuery(of sender: UserId, _ awaiting: Bool) {
        awaitingLists.withLock { lists in
            if awaiting {
                lists.insert(sender)
            } else {
                lists.remove(sender)
            }
        }
    }

    /// Whether `event` reads as `notCrossSigned` while its sender's list waits for a query.
    func awaitsSenderDevices(of event: EventNid, sentBy sender: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        reads.withLock { $0 += 1 }
        let notCrossSigned = try authenticity(of: event, sentBy: sender, in: txn) == .notCrossSigned
        return notCrossSigned && awaitingLists.withLock { $0.contains(sender) }
    }
}
