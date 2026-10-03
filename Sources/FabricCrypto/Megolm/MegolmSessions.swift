package import FabricCore

/// Megolm outbound state: the four-part ratchet, the session signing key and the next index (EI 1.3).
///
/// A value: `Megolm.encrypt` returns the successor, which must be committed before the ciphertext is
/// released, so no index is ever used twice (EI E2, C41).
package struct MegolmOutboundState: Sendable, CustomReflectable {
    /// Session ID: the Base64 Ed25519 public signing key.
    package let sessionId: MegolmSessionId
    /// Ratchet at `nextIndex`.
    package let ratchet: MegolmRatchet
    /// Session signing private key.
    package let signingKey: Ed25519PrivateKey

    /// A session from its parts.
    package init(ratchet: MegolmRatchet, signingKey: Ed25519PrivateKey) {
        sessionId = MegolmSessionId(signingKey: signingKey.publicKey)
        self.ratchet = ratchet
        self.signingKey = signingKey
    }

    /// Index of the next message.
    package var nextIndex: MessageIndex { ratchet.index }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// One held copy of a Megolm session: its earliest known ratchet and the key that signs its messages.
///
/// Immutable between merges: decryption never changes it (advanced ratchets live only in a
/// `MegolmRatchetCache`), so pre-decryption needs no writer (EI 1.20).
package struct MegolmInboundState: Sendable, CustomReflectable {
    /// Session ID: the Base64 Ed25519 public signing key.
    package let sessionId: MegolmSessionId
    /// The key every message of the session must be signed with.
    package let signingKey: Ed25519PublicKey
    /// The earliest known ratchet.
    package let ratchet: MegolmRatchet
    /// Whether this copy came with the creator's signature.
    package let origin: MegolmInboundOrigin

    /// A copy from its parts.
    package init(signingKey: Ed25519PublicKey, ratchet: MegolmRatchet, origin: MegolmInboundOrigin) {
        sessionId = MegolmSessionId(signingKey: signingKey)
        self.signingKey = signingKey
        self.ratchet = ratchet
        self.origin = origin
    }

    /// The first index this copy can decrypt.
    package var firstKnownIndex: MessageIndex { ratchet.index }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// How a held copy of a session was obtained, at the level FabricCrypto can tell; who sent it is recorded
/// by FabricE2EE as `SessionProvenance` (EI 1.21).
package enum MegolmInboundOrigin: Sendable, Equatable {
    /// From a signed session key (version 2) whose signature verified.
    case signedSessionKey
    /// From an unsigned export (version 1): forwarded, backed up, exported or bundled.
    case exportedKey
}

/// Whether one held copy of a session extends another (the merge rule of EI 1.21).
package enum RatchetConnection: Sendable, Equatable {
    /// Same signing key, and advancing the earlier ratchet to the later index yields the later ratchet.
    case connects
    /// Different signing keys, or ratchets that do not meet: two different sessions under one ID.
    case disjoint
}

/// A Megolm encryption with the successor that must commit before the ciphertext is released.
package struct MegolmEncryption: Sendable {
    /// The session after the ratchet advanced.
    package let successor: MegolmOutboundState
    /// The signed ciphertext.
    package let message: MegolmMessage
    /// The index used.
    package let index: MessageIndex
}

/// A Megolm decryption.
package struct MegolmDecryption: Sendable {
    /// The decrypted payload bytes.
    package let plaintext: SecretBytes
    /// The index the message used, for the replay guard (V5).
    package let index: MessageIndex
}
