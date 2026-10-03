internal import CryptoKit
package import FabricCore

/// HMAC-SHA-256 (RFC 2104) over CryptoKit's `SHA256`, whose output is a byte sequence, so no key or tag is
/// read through an unsafe API (EI 1.3).
///
/// The construction H((K ⊕ opad) ‖ H((K ⊕ ipad) ‖ m)) is written out on `SHA256` instead of calling
/// `HMAC<SHA256>`, because building a `SymmetricKey` for every call made each HMAC 2.7 times slower, and
/// the Megolm ratchet runs up to 768 HMACs with a new key each for one uncached advance (EI 1.33 budgets
/// the worst case at 1.5 ms). RFC 4231 and RFC 5869 vectors check it in `PrimitiveVectorTests`.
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
    /// must not allocate zeroing storage per step). Keys longer than the 64-byte block are hashed first.
    static func tag(rawKey: [UInt8], message: [UInt8]) -> [UInt8] {
        let key = rawKey.count > blockLength ? Array(SHA256.hash(data: rawKey)) : rawKey
        let padded = key + Array(repeating: 0, count: blockLength - key.count)
        var inner = SHA256()
        inner.update(data: padded.map { $0 ^ 0x36 })
        inner.update(data: message)
        var outer = SHA256()
        outer.update(data: padded.map { $0 ^ 0x5C })
        outer.update(data: Array(inner.finalize()))
        return Array(outer.finalize())
    }

    /// The SHA-256 block length, which HMAC pads its key to.
    private static let blockLength = 64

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
