package import FabricCore

/// The complete ratchet state of one Olm session (EI 1.3).
///
/// A value: `Olm` operations take one and return its successor with their output, and the caller commits
/// the successor in the transaction that stores or releases the output (EI E2). Not `Codable` and not
/// printable; `serialized()` is the only way out, as secret bytes for the sealed store.
package struct OlmSessionState: Sendable, CustomReflectable {
    /// Session ID: unpadded Base64 of SHA-256(identity key A ‖ base key A ‖ one-time key B).
    package let sessionId: OlmSessionId
    /// The three public keys the session was created from.
    package let keys: OlmSessionKeys
    /// Root key, sending chain and up to five receiving chains, each with up to forty skipped keys.
    package let ratchet: OlmRatchet
    /// Whether a message from the peer has been decrypted (pre-key messages stop then).
    package let establishment: OlmEstablishment

    /// A session from its parts; the ID is derived from the keys.
    package init(keys: OlmSessionKeys, ratchet: OlmRatchet, establishment: OlmEstablishment) {
        sessionId = OlmSessionId(keys: keys)
        self.keys = keys
        self.ratchet = ratchet
        self.establishment = establishment
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The public keys that identify an Olm session: the initiator's identity and base keys and the
/// responder's one-time key.
package struct OlmSessionKeys: Sendable, Hashable {
    /// I(A), the initiator's identity key.
    package let identityKey: Curve25519PublicKey
    /// E(A), the initiator's base key.
    package let baseKey: Curve25519PublicKey
    /// E(B), the responder's one-time or fallback key.
    package let oneTimeKey: Curve25519PublicKey

    /// Keys from their parts.
    package init(identityKey: Curve25519PublicKey, baseKey: Curve25519PublicKey, oneTimeKey: Curve25519PublicKey) {
        self.identityKey = identityKey
        self.baseKey = baseKey
        self.oneTimeKey = oneTimeKey
    }
}

/// The ID of an Olm session, as libolm and vodozemac compute it.
package struct OlmSessionId: Sendable, Hashable {
    /// The unpadded Base64 text.
    package let value: String

    /// The ID of the session created from `keys`.
    package init(keys: OlmSessionKeys) {
        value = Base64.encode(SHA256Digest.hash(keys.identityKey.bytes + keys.baseKey.bytes + keys.oneTimeKey.bytes))
    }
}

/// Whether a session has decrypted a message from its peer.
package enum OlmEstablishment: Sendable, Equatable {
    /// Created outbound and no reply decrypted yet: every encryption is a pre-key message.
    case awaitingReply
    /// A message from the peer was decrypted: encryptions are normal messages.
    case established
}

/// Whether a pre-key message belongs to a session.
package enum SessionMatch: Sendable, Equatable {
    /// The message carries the session's three keys.
    case matches
    /// The message belongs to another session.
    case differs
}

/// Long-term private keys of this device; never printable, never Codable.
package struct OlmAccountSecrets: Sendable, CustomReflectable {
    /// Curve25519 identity private key.
    package let identityKey: Curve25519PrivateKey
    /// Ed25519 device signing private key.
    package let signingKey: Ed25519PrivateKey

    /// Secrets from their parts.
    package init(identityKey: Curve25519PrivateKey, signingKey: Ed25519PrivateKey) {
        self.identityKey = identityKey
        self.signingKey = signingKey
    }

    /// New device keys from the system CSPRNG.
    package static func generate() throws(KeyValidationError) -> OlmAccountSecrets {
        var generator = SystemRandomNumberGenerator()
        return try generate(using: &generator)
    }

    /// New device keys drawn from `generator`.
    package static func generate(using generator: inout some RandomNumberGenerator) throws(KeyValidationError)
        -> OlmAccountSecrets
    {
        OlmAccountSecrets(
            identityKey: try Curve25519PrivateKey.generate(using: &generator),
            signingKey: try Ed25519PrivateKey.generate(using: &generator))
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// An Olm encryption together with the state that must be committed first.
package struct OlmEncryption: Sendable {
    /// The session after the chain advanced.
    package let successor: OlmSessionState
    /// The message to release only after `successor` is committed.
    package let message: OlmCiphertext
}

/// An Olm decryption together with the state that must be committed with any effect of the plaintext.
package struct OlmDecryption: Sendable {
    /// The session after the receiving chain advanced (skipped keys stored).
    package let successor: OlmSessionState
    /// The decrypted payload bytes.
    package let plaintext: SecretBytes
}

/// A new inbound session created from a pre-key message.
package struct InboundCreation: Sendable {
    /// The session to store in the same transaction that deletes the one-time key.
    package let session: OlmSessionState
    /// The payload of the pre-key message.
    package let plaintext: SecretBytes
}
