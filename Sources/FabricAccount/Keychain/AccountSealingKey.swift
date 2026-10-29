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
/// Whoever holds data sealed under the key follows `availabilityChanges()`: an unlock makes the same sealed rows
/// readable again without any commit, so a reader waiting through `unavailable` would otherwise never learn
/// that it can read (the `CredentialStore` re-reads the account's token on `.available`, EI 1.10).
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
    /// The availability transitions, for readers waiting through `unavailable`.
    private let changes = Broadcast<KeyAvailability>()

    /// A slot with no answer yet.
    init(account: AccountKey) {
        self.account = account
    }

    /// The key as currently known, without blocking.
    package func currentSealingKey() -> SealingKeyRead {
        read.withLock { $0 }
    }

    /// Every change between available and unavailable from now on: `.available` when a published key follows an
    /// unavailable answer, `.unavailable` when an unavailability follows a key. A republished key or a new reason
    /// for the same unavailability is not a change.
    package func availabilityChanges() -> TrackedStream<KeyAvailability> {
        changes.subscribe()
    }

    /// Replaces the answer (the custody check, after each Keychain read) and announces an availability change.
    func publish(_ answer: SealingKeyRead) {
        let change = read.withLock { current -> KeyAvailability? in
            defer { current = answer }
            switch (current, answer) {
            case (.unavailable, .available): return .available
            case (.available, .unavailable(let reason)): return .unavailable(reason)
            case (.available, .available), (.unavailable, .unavailable): return nil
            }
        }
        if let change {
            changes.send(change)
        }
    }
}

/// Whether an account's sealing key can be used, as `AccountSealingKey.availabilityChanges()` announces it.
package enum KeyAvailability: Sendable, Equatable {
    /// The key is in memory again: sealed rows that read `unavailable` can be read now.
    case available
    /// The key can no longer be used, for this reason.
    case unavailable(Unavailability)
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
