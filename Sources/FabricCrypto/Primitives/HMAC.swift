internal import CryptoKit
package import FabricCore

/// HMAC-SHA-256 over CryptoKit's `HMAC<SHA256>`, whose output is a byte sequence, so no key or tag is read
/// through an unsafe API (EI 1.3).
///
/// Keys derived by HMAC (Olm chain and message keys, Megolm ratchet parts) stay `SecretBytes`; tags that go
/// on the wire are plain bytes and are checked in constant time.
///
/// ```swift
/// let next = HMACSHA256.derive(key: chainKey, message: [0x02])
/// ```
package enum HMACSHA256 {
    /// The output length in bytes.
    package static let length = 32

    /// The HMAC of `message` under `key`, kept secret because it is itself key material.
    package static func derive(key: SecretBytes, message: [UInt8]) -> SecretBytes {
        SecretBytes(tag(key: key, message: message))
    }

    /// The HMAC of `message` under `key`, for authentication tags that are published.
    package static func tag(key: SecretBytes, message: [UInt8]) -> [UInt8] {
        key.withSecretBytes { tag(rawKey: $0, message: message) }
    }

    /// The HMAC under key bytes already revealed inside FabricCrypto (the Megolm ratchet's inner loop, which
    /// runs up to 1,020 times per advance and must not allocate zeroing storage per step).
    static func tag(rawKey: [UInt8], message: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: rawKey)))
    }

    /// Whether `received` equals the first `received.count` bytes of the tag, compared in constant time; an
    /// empty or over-long `received` never matches.
    package static func verify(_ received: [UInt8], key: SecretBytes, message: [UInt8]) -> ByteEquality {
        guard !received.isEmpty, received.count <= length else {
            return .different
        }
        return ConstantTime.equal(Array(tag(key: key, message: message).prefix(received.count)), received)
    }
}

/// SHA-256 digests of public data (session identifiers, key fingerprints).
package enum SHA256Digest {
    /// The 32-byte digest of `bytes`.
    package static func hash(_ bytes: [UInt8]) -> [UInt8] {
        Array(SHA256.hash(data: bytes))
    }
}
