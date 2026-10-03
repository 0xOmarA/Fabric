package import FabricCore

/// The source of one store's sealing key (declared in FabricStore, implemented by FabricAccount, backbone G2).
///
/// Transactions are synchronous and never await (backbone 2.3), so the provider answers from what it holds
/// in memory: EI's `KeyCustodian` reads the Keychain off the writer and publishes the result here. An answer
/// of `unavailable` makes every seal and unseal fail with `sealingKeyUnavailable`, which writes nothing and
/// never reads a row as absent (C29).
package protocol SealingKeyProvider: Sendable {
    /// The store's sealing key as currently known, without blocking.
    func currentSealingKey() -> SealingKeyRead
}

/// What the provider knows about the sealing key now.
package enum SealingKeyRead: Sendable {
    /// The key is in memory.
    case available(SealingKey)
    /// The key cannot be used now (locked keychain, pending dialog, denied).
    case unavailable(Unavailability)
}

/// A store's 32-byte AES-GCM sealing key (EI 1.6). Unloggable: it holds its bytes in `SecretBytes`.
package struct SealingKey: Sendable, CustomReflectable {
    /// The key material.
    let secret: SecretBytes

    /// Validates a 256-bit key.
    package init(_ secret: SecretBytes) throws(SealingKeyError) {
        guard secret.count == 32 else {
            throw .wrongLength(secret.count)
        }
        self.secret = secret
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Why bytes were refused as a sealing key.
package enum SealingKeyError: Error, Sendable, Equatable {
    /// A sealing key has 32 bytes; this many were given.
    case wrongLength(Int)
}
