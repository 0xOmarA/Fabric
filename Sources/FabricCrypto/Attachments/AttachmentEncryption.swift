package import FabricCore

/// What a recipient needs to open one encrypted attachment: the key, the IV and the SHA-256 of the
/// ciphertext (the `key`, `iv` and `hashes.sha256` of `EncryptedFile` without its `url`; EI 1.29).
///
/// FabricCrypto cannot see FabricProtocol's `EncryptedFile`, so the wire strings are produced and parsed
/// here and the content layer copies them across: `jwkKey` into `key.k`, `ivBase64` into `iv`,
/// `sha256Base64` into `hashes.sha256`. The value travels sealed in command and intent payloads (ES 1.5.7).
///
/// ```swift
/// let encryption = try AttachmentEncryption(jwkKey: file.key.k, ivBase64: file.iv, sha256Base64: digest)
/// ```
package struct AttachmentEncryption: Sendable, Equatable {
    /// The AES-256 key.
    package let key: AttachmentKey
    /// The initial counter block: 64 random bits, then a 64-bit counter (zero for files Fabric encrypts).
    package let iv: AESBlock
    /// The SHA-256 of the ciphertext, checked before any plaintext is used.
    package let ciphertextSHA256: [UInt8]

    /// The parts of a finished encryption.
    init(key: AttachmentKey, iv: AESBlock, ciphertextSHA256: [UInt8]) {
        self.key = key
        self.iv = iv
        self.ciphertextSHA256 = ciphertextSHA256
    }

    /// Parses a received `EncryptedFile`'s key, held as a secret, with its IV and SHA-256.
    package init(jwkKey: AttachmentKeyText, ivBase64: String, sha256Base64: String) throws(AttachmentFormatError) {
        try self.init(jwkKey: jwkKey.revealForAttachmentKey(), ivBase64: ivBase64, sha256Base64: sha256Base64)
    }

    /// Parses the strings of a received `EncryptedFile`: the JWK `k` (URL-safe or standard Base64, padded or
    /// not), the IV and the SHA-256 (standard Base64, padded or not).
    package init(jwkKey: String, ivBase64: String, sha256Base64: String) throws(AttachmentFormatError) {
        key = try AttachmentKey(jwk: jwkKey)
        do {
            iv = try AESBlock(try Base64.decode(ivBase64))
        } catch {
            throw .malformedIV
        }
        let digest: [UInt8]
        do {
            digest = try Base64.decode(sha256Base64)
        } catch {
            throw .malformedHash
        }
        guard digest.count == AttachmentEncryption.digestLength else {
            throw .malformedHash
        }
        ciphertextSHA256 = digest
    }

    /// The SHA-256 digest length.
    static let digestLength = 32

    /// The `iv` member: unpadded standard Base64.
    package var ivBase64: String { Base64.encode(iv.bytes) }
    /// The `hashes.sha256` member: unpadded standard Base64.
    package var sha256Base64: String { Base64.encode(ciphertextSHA256) }
}

/// The AES-256 key of one attachment: a fresh random value per file, never shared between a file and its
/// thumbnail. Unloggable (backbone 7.3).
package struct AttachmentKey: Sendable, Equatable, CustomReflectable {
    /// The 32 key bytes.
    let secret: SecretBytes

    /// The key length.
    static let length = 32

    /// A fresh key drawn from `generator`.
    init(using generator: inout some RandomNumberGenerator) {
        secret = RandomBytes.secret(count: Self.length, using: &generator)
    }

    /// Decodes a JWK `k`: URL-safe Base64 as the JWK format writes it, or standard Base64 as some clients
    /// write it, padded or not, decoded in constant time.
    init(jwk text: String) throws(AttachmentFormatError) {
        let standard = String(decoding: Array(text.utf8).map(AttachmentKey.toStandard), as: UTF8.self)
        let decoded: SecretBytes
        do {
            decoded = try ConstantTime.decodeBase64(standard)
        } catch {
            throw .malformedKey
        }
        guard decoded.count == Self.length else {
            throw .malformedKey
        }
        secret = decoded
    }

    /// The JWK `k` for the event content: unpadded URL-safe Base64 of the key.
    ///
    /// The text is key material, so the call is a reveal (lint L5): only the files that build attachment
    /// content may call it.
    package func revealJWKKey() -> String {
        revealJWKKeyText().revealForAttachmentKey()
    }

    /// The key as a JWK `k` held as a secret, for an `EncryptedFile` description.
    package func revealJWKKeyText() -> AttachmentKeyText {
        let standard = ConstantTime.encodeBase64(secret)
        return AttachmentKeyText(standard.withSecretBytes { String(decoding: $0.map(AttachmentKey.toURLSafe), as: UTF8.self) })
    }

    /// Key equality in constant time.
    package static func == (lhs: AttachmentKey, rhs: AttachmentKey) -> Bool {
        lhs.secret.withSecretBytes { ConstantTime.equal(rhs.secret, $0) } == .equal
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }

    /// Maps `-` to `+` and `_` to `/` without branching on the (secret) character.
    private static func toStandard(_ byte: UInt8) -> UInt8 {
        swap(byte, UInt8(ascii: "-"), UInt8(ascii: "+")) ^ swap(byte, UInt8(ascii: "_"), UInt8(ascii: "/")) ^ byte
    }

    /// Maps `+` to `-` and `/` to `_` without branching on the (secret) character.
    private static func toURLSafe(_ byte: UInt8) -> UInt8 {
        swap(byte, UInt8(ascii: "+"), UInt8(ascii: "-")) ^ swap(byte, UInt8(ascii: "/"), UInt8(ascii: "_")) ^ byte
    }

    /// `byte` with `from` replaced by `to` when they are equal, computed with arithmetic: the mask is all
    /// ones exactly when `byte == from`.
    private static func swap(_ byte: UInt8, _ from: UInt8, _ to: UInt8) -> UInt8 {
        let difference = UInt16(byte ^ from)
        let mask = UInt8(truncatingIfNeeded: (difference &- 1) >> 8)
        return byte ^ (mask & (from ^ to))
    }
}

/// Why the strings of a received `EncryptedFile` cannot open it.
package enum AttachmentFormatError: Error, Sendable, Equatable {
    /// The JWK `k` is not Base64 of 32 bytes.
    case malformedKey
    /// The IV is not Base64 of 16 bytes.
    case malformedIV
    /// The SHA-256 is not Base64 of 32 bytes.
    case malformedHash
}
