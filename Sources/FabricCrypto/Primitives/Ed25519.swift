internal import CryptoKit
package import FabricCore
internal import Foundation

/// A validated Ed25519 public key (device, cross-signing, Megolm signing) (EI 1.3).
///
/// Parsing accepts exactly what vodozemac accepts: 32 bytes that decompress to a curve point. Small-order
/// points parse (vodozemac parses them too) but never verify anything: CryptoKit alone would accept the
/// universal forgery under the identity point, so `verifies` refuses small-order keys and nonces first, as
/// ed25519-dalek's `verify_strict` does (C65).
///
/// ```swift
/// let key = try Ed25519PublicKey(base64: deviceKeys.ed25519)
/// guard key.verifies(signature, over: canonicalBytes) == .valid else { ... }
/// ```
package struct Ed25519PublicKey: Sendable, Hashable {
    /// The 32 key bytes.
    package let bytes: [UInt8]
    /// Whether the point has small order, decided once at parse time instead of at every verification.
    private let order: PointOrder

    /// The key length in bytes.
    package static let length = 32

    /// Validates length and point decoding.
    package init(validating bytes: [UInt8]) throws(KeyValidationError) {
        guard bytes.count == Self.length else {
            throw .wrongLength(expected: Self.length, found: bytes.count)
        }
        guard SmallOrder.isEdwardsPoint(bytes) else {
            throw .notOnCurve
        }
        self.bytes = bytes
        order = SmallOrder.isEdwards(bytes) ? .small : .large
    }

    /// Decodes and validates the Base64 form used in key objects and as the Megolm session ID.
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

    /// Verifies a signature over exact bytes; never compares signature bytes (CryptoKit signs randomised).
    package func verifies(_ signature: Ed25519Signature, over message: [UInt8]) -> SignatureCheck {
        guard order == .large, !SmallOrder.isEdwards(Array(signature.bytes.prefix(32))) else {
            return .invalid
        }
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: bytes) else {
            return .invalid
        }
        return key.isValidSignature(signature.bytes, for: message) ? .valid : .invalid
    }

    /// A key derived from a private key, which is always a valid point of large order.
    fileprivate init(derived bytes: [UInt8]) {
        self.bytes = bytes
        order = .large
    }
}

/// Whether a curve point lies in the small subgroup of order dividing 8.
private enum PointOrder: Sendable, Hashable {
    /// One of the eight small-order points; nothing verifies under it.
    case small
    /// A point of the prime-order subgroup (or a mixed point), usable as a key.
    case large
}

/// An Ed25519 signature: the 32-byte nonce point R followed by the 32-byte scalar S.
package struct Ed25519Signature: Sendable, Hashable {
    /// The 64 signature bytes.
    package let bytes: [UInt8]

    /// The signature length in bytes.
    package static let length = 64

    /// Validates the length; the content is judged only by `Ed25519PublicKey.verifies`.
    package init(validating bytes: [UInt8]) throws(KeyValidationError) {
        guard bytes.count == Self.length else {
            throw .wrongLength(expected: Self.length, found: bytes.count)
        }
        self.bytes = bytes
    }

    /// Decodes the Base64 form used in `signatures` objects.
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
}

/// An Ed25519 private key (device signing key, Megolm session signing key), never printable.
///
/// The secret is the 32-byte seed of RFC 8032, the form CryptoKit's `rawRepresentation` and vodozemac's
/// non-expanded keys use.
package struct Ed25519PrivateKey: Sendable, CustomReflectable {
    /// The 32-byte seed.
    package let seed: SecretBytes
    /// The matching public key.
    package let publicKey: Ed25519PublicKey

    /// Wraps a stored seed and derives the public key.
    package init(seed: SecretBytes) throws(KeyValidationError) {
        let derived = try seed.withSecretBytes { bytes throws(KeyValidationError) -> [UInt8] in
            guard bytes.count == Ed25519PublicKey.length else {
                throw .wrongLength(expected: Ed25519PublicKey.length, found: bytes.count)
            }
            do {
                return Array(try Curve25519.Signing.PrivateKey(rawRepresentation: bytes).publicKey.rawRepresentation)
            } catch {
                /* CryptoKit refuses only a wrong length, which the guard above already excludes. */
                throw .wrongLength(expected: Ed25519PublicKey.length, found: bytes.count)
            }
        }
        self.seed = seed
        self.publicKey = Ed25519PublicKey(derived: derived)
    }

    /// A fresh key from the system CSPRNG.
    package static func generate() throws(KeyValidationError) -> Ed25519PrivateKey {
        try Ed25519PrivateKey(seed: RandomBytes.secret(count: Ed25519PublicKey.length))
    }

    /// A fresh key drawn from `generator` (seeded generators in tests).
    package static func generate(using generator: inout some RandomNumberGenerator) throws(KeyValidationError)
        -> Ed25519PrivateKey
    {
        try Ed25519PrivateKey(seed: RandomBytes.secret(count: Ed25519PublicKey.length, using: &generator))
    }

    /// Signs exact bytes; CryptoKit's signatures are randomised, so two signatures of one message differ and
    /// both verify.
    package func sign(_ message: [UInt8]) throws(SigningError) -> Ed25519Signature {
        do {
            let signature = try seed.withSecretBytes { bytes in
                try Curve25519.Signing.PrivateKey(rawRepresentation: bytes).signature(for: message)
            }
            return try Ed25519Signature(validating: Array(signature))
        } catch {
            throw .failed
        }
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The result of a signature check.
package enum SignatureCheck: Sendable, Equatable {
    /// The signature is valid for the key and message.
    case valid
    /// The signature does not verify.
    case invalid
}

/// Why signing produced no signature.
package enum SigningError: Error, Sendable, Equatable {
    /// CryptoKit reported a failure (it documents none for a well-formed key).
    case failed
}
