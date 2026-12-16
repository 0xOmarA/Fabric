package import FabricCore
package import FabricStore
internal import FabricTestTime
internal import Synchronization

/// An in-memory secret store for tests that must never touch the login keychain (backbone 5.3, EI 4.2).
///
/// It answers the three ways a real store can: the item is `present`, the store says it is `absent`, or the
/// store cannot answer now (`unavailable`, for a locked keychain or a pending dialog). Tests switch the whole
/// store to `unavailable` to play PN-S43 and C29: the agent that cannot read the sealing key must write
/// nothing and must not treat the silence as "no key". Nothing is persisted, so a new instance is an empty
/// store, and no instance can request a permission or show a prompt.
///
/// ```swift
/// let secrets = EphemeralSecretStore()
/// try secrets.provisionSealingKey(SecretItemName.sealingKey, seed: 1)
/// let keys = secrets.sealingKeyProvider(for: .sealingKey)
/// secrets.setAnswering(.unavailable(.locked))
/// ```
package final class EphemeralSecretStore: Sendable {
    /// The items and whether the store currently answers.
    private let state = Mutex(EphemeralSecretState())

    /// An empty store that answers every read.
    package init() {}

    /// What the store knows about `item`; `unavailable` while the store is not answering.
    package func read(_ item: SecretItemName) -> EphemeralSecretRead {
        state.withLock { state in
            switch state.answering {
            case .unavailable(let reason): .unavailable(reason)
            case .answering: state.items[item].map(EphemeralSecretRead.present) ?? .absent
            }
        }
    }

    /// Stores `secret` under `item`, replacing any earlier one.
    package func write(_ secret: SecretBytes, to item: SecretItemName) throws(EphemeralSecretStoreError) {
        try state.withLock { state throws(EphemeralSecretStoreError) in
            try state.requireAnswering()
            state.items[item] = secret
        }
    }

    /// Removes `item`; removing an item that is not there is not an error.
    package func delete(_ item: SecretItemName) throws(EphemeralSecretStoreError) {
        try state.withLock { state throws(EphemeralSecretStoreError) in
            try state.requireAnswering()
            state.items[item] = nil
        }
    }

    /// Switches the whole store between answering and unavailable.
    package func setAnswering(_ answering: EphemeralSecretAnswering) {
        state.withLock { $0.answering = answering }
    }

    /// Stores a 32-byte sealing key derived from `seed` under `item`, so every process of a test that uses the
    /// same seed derives the same key.
    package func provisionSealingKey(_ item: SecretItemName, seed: UInt64) throws(EphemeralSecretStoreError) {
        var generator = SplitMix64(mixing: seed)
        try write(SecretBytes(generator.bytes(count: 32)), to: item)
    }

    /// The sealing-key source of a store file, reading `item` on every call so a later `setAnswering` or
    /// `delete` shows up in the next seal.
    package func sealingKeyProvider(for item: SecretItemName) -> EphemeralSealingKeys {
        EphemeralSealingKeys(store: self, item: item)
    }
}

/// A `SealingKeyProvider` over one item of an `EphemeralSecretStore`.
///
/// An absent or wrongly sized item is reported as `unavailable(.denied)`: the provider has no key to give and
/// the store layer must fail the seal rather than read a row as absent (C29). It never invents a key.
package struct EphemeralSealingKeys: SealingKeyProvider {
    /// The store the key lives in.
    private let store: EphemeralSecretStore
    /// The item holding the key.
    private let item: SecretItemName

    /// A provider of `item` in `store`.
    package init(store: EphemeralSecretStore, item: SecretItemName) {
        self.store = store
        self.item = item
    }

    /// The key as the store holds it now.
    package func currentSealingKey() -> SealingKeyRead {
        switch store.read(item) {
        case .present(let secret):
            do {
                return .available(try SealingKey(secret))
            } catch {
                return .unavailable(.denied)
            }
        case .absent:
            return .unavailable(.denied)
        case .unavailable(let reason):
            return .unavailable(reason)
        }
    }
}

/// The name of one secret item: non-empty, so a test cannot address "nothing".
package struct SecretItemName: Sendable, Hashable, CustomStringConvertible {
    /// The item name.
    package let rawValue: String

    /// Validates a non-empty name.
    package init(_ rawValue: String) throws(SecretItemNameError) {
        guard !rawValue.isEmpty else {
            throw .empty
        }
        self.rawValue = rawValue
    }

    /// The conventional item holding an account store's sealing key.
    package static let sealingKey = SecretItemName(validated: "store-sealing-key")

    /// The name itself; item names are test constants.
    package var description: String { rawValue }

    /// Wraps a name known to be valid.
    private init(validated rawValue: String) {
        self.rawValue = rawValue
    }
}

/// What a read of the store answered; the cases are never collapsed (backbone 5.3).
package enum EphemeralSecretRead: Sendable {
    /// The item exists.
    case present(SecretBytes)
    /// The store answered that no item exists.
    case absent
    /// The store could not answer now.
    case unavailable(Unavailability)
}

/// Whether the store currently answers reads and writes.
package enum EphemeralSecretAnswering: Sendable, Equatable {
    /// Reads and writes work.
    case answering
    /// Every read answers `unavailable` and every write fails, for this reason.
    case unavailable(Unavailability)
}

/// The mutable part of the store, guarded by its lock.
private struct EphemeralSecretState {
    /// The stored secrets.
    var items: [SecretItemName: SecretBytes] = [:]
    /// Whether the store answers.
    var answering = EphemeralSecretAnswering.answering

    /// Fails when the store is not answering, the way a locked keychain refuses a write.
    func requireAnswering() throws(EphemeralSecretStoreError) {
        if case .unavailable(let reason) = answering {
            throw .unavailable(reason)
        }
    }
}

/// Why a write or delete was refused.
package enum EphemeralSecretStoreError: Error, Sendable, Equatable {
    /// The store is switched to unavailable.
    case unavailable(Unavailability)
}

/// Why a secret item name was refused.
package enum SecretItemNameError: Error, Sendable, Equatable {
    /// Names are not empty.
    case empty
}
