package import FabricCore
internal import FabricCrypto

/// A crypto value with a payload layout `CryptoStateCodec` can wrap in its per-row version (EI 1.5).
///
/// The payload stays secret end to end: it is produced and consumed as `SecretBytes`, and only the codec,
/// on the reveal allowlist, reads its bytes to seal them.
protocol CryptoStateValue {
    /// The payload layout of this value.
    var cryptoState: SecretBytes { get }
    /// Restores a value from its payload layout; any defect is a decoding error, never a default.
    init(cryptoState: SecretBytes) throws(CryptoStateDecodingError)
}

/// The complete Olm ratchet state, in FabricCrypto's format-tagged session layout.
extension OlmSessionState: CryptoStateValue {
    /// The session layout.
    var cryptoState: SecretBytes { serialized() }

    /// Restores a session from its layout.
    init(cryptoState: SecretBytes) throws(CryptoStateDecodingError) {
        try self.init(serialized: cryptoState)
    }
}

/// The device's long-term private keys, in FabricCrypto's format-tagged account layout.
extension OlmAccountSecrets: CryptoStateValue {
    /// The account layout.
    var cryptoState: SecretBytes { serialized() }

    /// Restores the secrets from their layout.
    init(cryptoState: SecretBytes) throws(CryptoStateDecodingError) {
        try self.init(serialized: cryptoState)
    }
}

/// An outbound Megolm session, in FabricCrypto's format-tagged outbound layout.
extension MegolmOutboundState: CryptoStateValue {
    /// The outbound layout.
    var cryptoState: SecretBytes { serialized() }

    /// Restores the session from its layout.
    init(cryptoState: SecretBytes) throws(CryptoStateDecodingError) {
        try self.init(serialized: cryptoState)
    }
}

/// A copy of an inbound Megolm session, in FabricCrypto's format-tagged inbound layout.
extension MegolmInboundState: CryptoStateValue {
    /// The inbound layout.
    var cryptoState: SecretBytes { serialized() }

    /// Restores the copy from its layout.
    init(cryptoState: SecretBytes) throws(CryptoStateDecodingError) {
        try self.init(serialized: cryptoState)
    }
}

/// A signed Megolm session key (version 2), stored as its exact wire bytes: the index-0 key of an outbound
/// session, kept for late shares and the own inbound copy (EI 1.19).
extension MegolmSessionKey: CryptoStateValue {
    /// The wire bytes.
    var cryptoState: SecretBytes { bytes }

    /// Restores the key from its wire bytes; a wrong length or version byte reads as `truncated`.
    init(cryptoState: SecretBytes) throws(CryptoStateDecodingError) {
        do {
            try self.init(decoding: cryptoState)
        } catch {
            throw .truncated
        }
    }
}

/// A Curve25519 private key (one-time and fallback keys), stored as its 32 secret bytes.
extension Curve25519PrivateKey: CryptoStateValue {
    /// The 32 secret bytes.
    var cryptoState: SecretBytes { secret }

    /// Restores the key, validating length and the derived public key.
    init(cryptoState: SecretBytes) throws(CryptoStateDecodingError) {
        do {
            try self.init(secret: cryptoState)
        } catch {
            throw .invalidKey(error)
        }
    }
}

/// The secret half of a cross-signing or backup key (`private_key.secret`): 32 bytes, an Ed25519 seed or a
/// Curve25519 secret depending on `PrivateKeyUsage`.
package struct PrivateKeyMaterial: Sendable, CustomReflectable, CryptoStateValue {
    /// The 32 secret bytes.
    package let secret: SecretBytes

    /// The length every private key of `private_key` has.
    package static let length = 32

    /// Validates 32 secret bytes.
    package init(_ secret: SecretBytes) throws(PrivateKeyMaterialError) {
        guard secret.count == Self.length else {
            throw .wrongLength(secret.count)
        }
        self.secret = secret
    }

    /// The 32 secret bytes.
    var cryptoState: SecretBytes { secret }

    /// Restores the material; any other length reads as `truncated`.
    init(cryptoState: SecretBytes) throws(CryptoStateDecodingError) {
        do {
            try self.init(cryptoState)
        } catch {
            throw .truncated
        }
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Why bytes were refused as private key material.
package enum PrivateKeyMaterialError: Error, Sendable, Equatable {
    /// Private keys have 32 bytes; this many were given.
    case wrongLength(Int)
}
