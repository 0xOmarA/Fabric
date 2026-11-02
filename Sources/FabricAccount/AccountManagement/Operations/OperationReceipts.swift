package import FabricCore
internal import Synchronization

/// What an account operation's answer said beyond its success, kept for the run that waits for it (EI 1.34): a
/// succeeded intent's row is deleted in its recording transaction, so the one fact of the answer the settings show
/// (the identity server's unbind result of a deactivation or a contact's removal, `account_deactivation.yaml`,
/// `administrative_contact.yaml`) travels beside the store, in the owner's memory, keyed by the intent's trace.
///
/// The operation records its receipt when its request succeeds, and `OwnerOperations` takes it once the intent ended
/// succeeded; a receipt nobody takes (an intent an agent's command submitted, or one the run stopped following) is
/// dropped once `capacity` newer ones arrived, so the holder never grows beyond that. A receipt is never written to the
/// store: after a relaunch or in another process the run answers without one, which the settings read as "not reported".
///
/// ```swift
/// context.receipts.record(.identityServerUnbind(.noSupport), for: trace)
/// let receipt = runtime.receipts.take(for: trace)
/// ```
package final class OperationReceipts: Sendable {
    /// How many receipts are kept at most.
    package static let capacity = 16

    /// The receipts, oldest first.
    private let held = Mutex<[HeldReceipt]>([])

    /// An empty holder.
    package init() {}

    /// Keeps `receipt` of the intent whose trace is `trace`, dropping the oldest when `capacity` are held.
    package func record(_ receipt: OperationReceipt, for trace: TraceID) {
        held.withLock { held in
            held.removeAll { $0.trace == trace }
            held.append(HeldReceipt(trace: trace, receipt: receipt))
            if held.count > Self.capacity {
                held.removeFirst(held.count - Self.capacity)
            }
        }
    }

    /// The receipt of the intent whose trace is `trace`, removed; none when its request recorded none.
    package func take(for trace: TraceID) -> OperationReceipt? {
        held.withLock { held in
            guard let index = held.firstIndex(where: { $0.trace == trace }) else {
                return nil
            }
            return held.remove(at: index).receipt
        }
    }

    /// How many receipts are held (tests and diagnostics).
    package var count: Int {
        held.withLock { $0.count }
    }
}

/// One held receipt.
private struct HeldReceipt: Sendable {
    /// The intent's trace.
    let trace: TraceID
    /// The receipt.
    let receipt: OperationReceipt
}

/// What a succeeded account operation's answer said that the settings show.
package enum OperationReceipt: Sendable, Equatable {
    /// The homeserver's `id_server_unbind_result`.
    case identityServerUnbind(IdentityServerUnbindResult)
}

/// Whether the homeserver could unbind the account's addresses from the identity server (`id_server_unbind_result`).
package enum IdentityServerUnbindResult: Sendable, Equatable {
    /// Every address was unbound.
    case success
    /// At least one address could not be unbound: it may still be linked on the identity server.
    case noSupport

    /// The result of the wire value `text`; none for a value this build does not know.
    package init?(_ text: String) {
        switch text {
        case "success": self = .success
        case "no-support": self = .noSupport
        default: return nil
        }
    }
}
