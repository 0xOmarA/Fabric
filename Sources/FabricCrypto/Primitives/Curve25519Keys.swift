internal import CryptoKit
package import FabricCore
internal import Foundation

/// A validated Curve25519 public key (identity, one-time, fallback, ratchet, ephemeral) (EI 1.3).
///
/// Length and the low-order points are checked before any agreement can use the key, so a session with a
/// peer that published an all-zero or other low-order key is refused at the first step, as vodozemac
/// refuses it at agreement time (C65). The bytes are kept exactly as received, top bit included, so a key
/// re-encodes to the spelling its sender used.
///
/// Equality and hashing are on the point, not the spelling: X25519 ignores bit 255 and reduces modulo p,
/// so two encodings of one u-coordinate are one key. vodozemac compares keys the same way (through
/// curve25519-dalek's `MontgomeryPoint`), which is why a pre-key message whose one-time or identity key
/// differs from the published one only in its top bit still matches it there and must match it here.
///
/// ```swift
/// let key = try Curve25519PublicKey(base64: deviceKeys.curve25519)
/// ```
package struct Curve25519PublicKey: Sendable, Hashable {
    /// The 32 key bytes; public material, logged only hash-masked.
    package let bytes: [UInt8]
    /// The canonical encoding of the u-coordinate (bit 255 clear, reduced modulo p), which equality and
    /// hashing use.
    private let point: [UInt8]

    /// The key length in bytes.
    package static let length = 32

    /// Validates length and rejects the low-order points before any agreement uses the key.
    package init(validating bytes: [UInt8]) throws(KeyValidationError) {
        guard bytes.count == Self.length else {
            throw .wrongLength(expected: Self.length, found: bytes.count)
        }
        let point = FieldElement(littleEndian: bytes).canonicalBytes
        guard !SmallOrder.isMontgomery(canonical: point) else {
            throw .lowOrderPoint
        }
        self.bytes = bytes
        self.point = point
    }

    /// Decodes and validates the Base64 form used in key objects and messages.
    package init(base64: String) throws(KeyValidationError) {
        let decoded: [UInt8]
        do {
            decoded = try Base64.decode(base64)
        } catch {
            throw .badEncoding
        }
        try self.init(validating: decoded)
    }

    /// The unpadded Base64 form.
    package var base64: String { Base64.encode(bytes) }

    /// Whether two keys name the same point, whatever their spelling.
    package static func == (lhs: Curve25519PublicKey, rhs: Curve25519PublicKey) -> Bool {
        lhs.point == rhs.point
    }

    /// Hashes the point, consistently with `==`.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(point)
    }

    /// A key derived from a private key by scalar multiplication, which is never low-order and is already
    /// canonical.
    fileprivate init(derived bytes: [UInt8]) {
        self.bytes = bytes
        point = bytes
    }
}

/// A Curve25519 private key (identity, one-time, fallback, ratchet or base key), never printable.
///
/// The scalar is the 32 random bytes as stored; clamping happens inside each agreement, as in CryptoKit and
/// vodozemac, so the same bytes produce the same public key in both.
package struct Curve25519PrivateKey: Sendable, CustomReflectable {
    /// The 32 private bytes.
    package let secret: SecretBytes
    /// The matching public key.
    package let publicKey: Curve25519PublicKey

    /// Wraps stored private bytes and derives the public key.
    package init(secret: SecretBytes) throws(KeyValidationError) {
        let derived = try secret.withSecretBytes { bytes throws(KeyValidationError) -> [UInt8] in
            guard bytes.count == Curve25519PublicKey.length else {
                throw .wrongLength(expected: Curve25519PublicKey.length, found: bytes.count)
            }
            do {
                return Array(try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes).publicKey.rawRepresentation)
            } catch {
                /* CryptoKit refuses only a wrong length, which the guard above already excludes. */
                throw .wrongLength(expected: Curve25519PublicKey.length, found: bytes.count)
            }
        }
        self.secret = secret
        self.publicKey = Curve25519PublicKey(derived: derived)
    }

    /// A fresh key from the system CSPRNG.
    package static func generate() throws(KeyValidationError) -> Curve25519PrivateKey {
        try Curve25519PrivateKey(secret: RandomBytes.secret(count: Curve25519PublicKey.length))
    }

    /// A fresh key drawn from `generator` (seeded generators in tests).
    package static func generate(using generator: inout some RandomNumberGenerator) throws(KeyValidationError)
        -> Curve25519PrivateKey
    {
        try Curve25519PrivateKey(secret: RandomBytes.secret(count: Curve25519PublicKey.length, using: &generator))
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }

    /// The CryptoKit form of the key, for agreements.
    func cryptoKitKey() throws(KeyValidationError) -> Curve25519.KeyAgreement.PrivateKey {
        do {
            return try secret.withSecretBytes { try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: $0) }
        } catch {
            throw .wrongLength(expected: Curve25519PublicKey.length, found: secret.count)
        }
    }
}
