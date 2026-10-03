package import FabricCore
package import FabricStore
internal import Synchronization

/// One account's sealing key as this process currently knows it: the `SealingKeyProvider` its writer, readers
/// and inbox are built with (backbone G2, DC 2.4).
///
/// EI 1.6 sketches `KeyCustodian` itself as the provider, but the provider protocol is synchronous and names no
/// account (transactions never await, backbone 2.3), so the custodian hands out one of these per account
/// instead. It answers from memory: the custody check publishes the key when it finds the item matched to the
/// store, and an unavailable item when the keychain cannot answer, so every seal and unseal fails with
/// `sealingKeyUnavailable` and nothing reads as absent (C29). Before the first check it reports
/// `interactionRequired`, the same answer a read still pending past its deadline gives.
///
/// ```swift
/// let keys = custodian.sealingKey(for: account)
/// let readers = try ReaderPool(store: store, connections: .forRole(.agent), profile: .agent, sealing: keys)
/// ```
package final class AccountSealingKey: SealingKeyProvider {
    /// The account whose key this is.
    package let account: AccountKey
    /// The current answer.
    private let read = Mutex(SealingKeyRead.unavailable(.interactionRequired))

    /// A slot with no answer yet.
    init(account: AccountKey) {
        self.account = account
    }

    /// The key as currently known, without blocking.
    package func currentSealingKey() -> SealingKeyRead {
        read.withLock { $0 }
    }

    /// Replaces the answer (the custody check, after each Keychain read).
    func publish(_ answer: SealingKeyRead) {
        read.withLock { $0 = answer }
    }
}

/// The custodian's slots, one per account, shared without the actor so the provider answers synchronously.
final class SealingKeySlots: Sendable {
    /// The slots by account.
    private let slots = Mutex<[AccountKey: AccountSealingKey]>([:])

    /// An empty set.
    init() {}

    /// The slot of `account`, created on first use; every caller gets the same object.
    func slot(for account: AccountKey) -> AccountSealingKey {
        slots.withLock { slots in
            if let existing = slots[account] {
                return existing
            }
            let created = AccountSealingKey(account: account)
            slots[account] = created
            return created
        }
    }
}
