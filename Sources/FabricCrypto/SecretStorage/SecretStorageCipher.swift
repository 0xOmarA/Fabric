package import FabricCore

/// The `m.secret_storage.v1.aes-hmac-sha2` cipher (spec "Secrets"; EI 1.3, 1.25).
///
/// A secret is encrypted under keys that HKDF-SHA-256 derives from the secret-storage key with 32 zero bytes
/// of salt and the secret's name as info: AES-256-CTR with a random IV whose bit 63 is cleared, then
/// HMAC-SHA-256 over the ciphertext. The key check of a key description is the same construction over 32
/// zero bytes with an empty name. Decryption checks the full 32-byte MAC in constant time before it
/// decrypts anything.
///
/// ```swift
/// let stored = try SecretStorageCipher.encrypt(privateKeyBase64, name: "m.cross_signing.master", key: key)
/// let secret = try SecretStorageCipher.decrypt(stored, name: "m.cross_signing.master", key: key)
/// ```
package enum SecretStorageCipher {
    /// Encrypts a secret under `key` with an IV from the system CSPRNG.
    package static func encrypt(_ secret: SecretBytes, name: String, key: SecretStorageKey) throws(SecretStorageError)
        -> SecretStorageCiphertext
    {
        var generator = SystemRandomNumberGenerator()
        return try encrypt(secret, name: name, key: key, using: &generator)
    }

    /// Encrypts a secret under `key` with an IV drawn from `generator`.
    package static func encrypt(
        _ secret: SecretBytes, name: String, key: SecretStorageKey, using generator: inout some RandomNumberGenerator
    ) throws(SecretStorageError) -> SecretStorageCiphertext {
        let iv = try freshIV(using: &generator)
        let keys = try SecretStorageKeys(key, name: name)
        do {
            let ciphertext = try secret.withSecretBytes { bytes throws(CipherError) in
                try AESCTR.apply(key: keys.aes, iv: iv, to: bytes)
            }
            return SecretStorageCiphertext(iv: iv, ciphertext: ciphertext, mac: HMACSHA256.tag(key: keys.mac, message: ciphertext))
        } catch {
            throw .cipher(error)
        }
    }

    /// Decrypts a stored secret after checking its MAC; a MAC that differs (wrong key, wrong name, altered
    /// ciphertext) is `badMac`.
    package static func decrypt(_ encrypted: SecretStorageCiphertext, name: String, key: SecretStorageKey)
        throws(SecretStorageError) -> SecretBytes
    {
        let keys = try SecretStorageKeys(key, name: name)
        guard ConstantTime.equal(HMACSHA256.tag(key: keys.mac, message: encrypted.ciphertext), encrypted.mac) == .equal else {
            throw .badMac
        }
        do {
            var plaintext = try AESCTR.apply(key: keys.aes, iv: encrypted.iv, to: encrypted.ciphertext)
            defer { plaintext.replaceSubrange(plaintext.indices, with: repeatElement(0, count: plaintext.count)) }
            return SecretBytes(plaintext)
        } catch {
            throw .cipher(error)
        }
    }

    /// The `iv` and `mac` a new key description carries, so another device can tell whether a typed key is
    /// right, with an IV from the system CSPRNG.
    package static func keyCheck(for key: SecretStorageKey) throws(SecretStorageError) -> SecretStorageKeyCheck {
        var generator = SystemRandomNumberGenerator()
        return try keyCheck(for: key, using: &generator)
    }

    /// The key check with an IV drawn from `generator`.
    package static func keyCheck(for key: SecretStorageKey, using generator: inout some RandomNumberGenerator)
        throws(SecretStorageError) -> SecretStorageKeyCheck
    {
        let iv = try freshIV(using: &generator)
        return SecretStorageKeyCheck(iv: iv, mac: try checkMac(key, iv: iv))
    }

    /// Whether `key` produces the description's check MAC (compared in constant time).
    package static func verify(_ check: SecretStorageKeyCheck, key: SecretStorageKey) throws(SecretStorageError)
        -> ByteEquality
    {
        ConstantTime.equal(try checkMac(key, iv: check.iv), check.mac)
    }

    /// The MAC of 32 zero bytes encrypted under the empty-name keys.
    private static func checkMac(_ key: SecretStorageKey, iv: AESBlock) throws(SecretStorageError) -> [UInt8] {
        let keys = try SecretStorageKeys(key, name: "")
        do {
            let ciphertext = try AESCTR.apply(key: keys.aes, iv: iv, to: Array(repeating: 0, count: 32))
            return HMACSHA256.tag(key: keys.mac, message: ciphertext)
        } catch {
            throw .cipher(error)
        }
    }

    /// Sixteen random bytes with bit 63 (the top bit of byte 8) cleared, which keeps a 64-bit and a 128-bit
    /// counter in step for any secret shorter than 2^63 blocks.
    private static func freshIV(using generator: inout some RandomNumberGenerator) throws(SecretStorageError) -> AESBlock {
        let random = RandomBytes.bytes(count: AESBlock.length, using: &generator)
        let cleared = random.enumerated().map { $0.offset == 8 ? $0.element & 0x7F : $0.element }
        do {
            return try AESBlock(cleared)
        } catch {
            throw .cipher(error)
        }
    }
}

/// The AES and MAC keys HKDF derives for one secret name.
private struct SecretStorageKeys {
    /// The AES-256 key: HKDF bytes 0 to 31.
    let aes: AES256Key
    /// The HMAC-SHA-256 key: HKDF bytes 32 to 63.
    let mac: SecretBytes

    /// Derives the keys for `name` (empty for the key check).
    init(_ key: SecretStorageKey, name: String) throws(SecretStorageError) {
        let derived = HKDF.sha256(input: key.secret, salt: .zero, info: Array(name.utf8), length: .rootAndChain)
        do {
            aes = try AES256Key(derived.withSecretBytes { SecretBytes(Array($0.prefix(32))) })
        } catch {
            throw .cipher(error)
        }
        mac = derived.withSecretBytes { SecretBytes(Array($0.dropFirst(32))) }
    }
}

/// The `iv`, `ciphertext` and `mac` of one entry of a secret's `encrypted` map.
package struct SecretStorageCiphertext: Sendable, Equatable {
    /// The AES-CTR initial counter block.
    package let iv: AESBlock
    /// The encrypted secret.
    package let ciphertext: [UInt8]
    /// HMAC-SHA-256 over the ciphertext.
    package let mac: [UInt8]

    /// Parts produced by `SecretStorageCipher.encrypt`.
    init(iv: AESBlock, ciphertext: [UInt8], mac: [UInt8]) {
        self.iv = iv
        self.ciphertext = ciphertext
        self.mac = mac
    }

    /// Decodes the account-data strings; each may be padded or unpadded Base64, since some implementations
    /// write padding (spec note).
    package init(ivBase64: String, ciphertextBase64: String, macBase64: String) throws(SecretStorageError) {
        iv = try SecretStorageEncoding.block(ivBase64)
        ciphertext = try SecretStorageEncoding.bytes(ciphertextBase64)
        mac = try SecretStorageEncoding.bytes(macBase64)
    }

    /// The `iv` member as unpadded Base64.
    package var ivBase64: String { Base64.encode(iv.bytes) }
    /// The `ciphertext` member as unpadded Base64.
    package var ciphertextBase64: String { Base64.encode(ciphertext) }
    /// The `mac` member as unpadded Base64.
    package var macBase64: String { Base64.encode(mac) }
}

/// The optional `iv` and `mac` of a key description, which let a client check a typed key.
package struct SecretStorageKeyCheck: Sendable, Equatable {
    /// The AES-CTR initial counter block.
    package let iv: AESBlock
    /// HMAC-SHA-256 over 32 encrypted zero bytes.
    package let mac: [UInt8]

    /// Parts produced by `SecretStorageCipher.keyCheck`.
    init(iv: AESBlock, mac: [UInt8]) {
        self.iv = iv
        self.mac = mac
    }

    /// Decodes the description's strings, padded or unpadded Base64.
    package init(ivBase64: String, macBase64: String) throws(SecretStorageError) {
        iv = try SecretStorageEncoding.block(ivBase64)
        mac = try SecretStorageEncoding.bytes(macBase64)
    }

    /// The `iv` member as unpadded Base64.
    package var ivBase64: String { Base64.encode(iv.bytes) }
    /// The `mac` member as unpadded Base64.
    package var macBase64: String { Base64.encode(mac) }
}

/// The Base64 rules of secret-storage account data.
private enum SecretStorageEncoding {
    /// Bytes from padded or unpadded standard Base64.
    static func bytes(_ text: String) throws(SecretStorageError) -> [UInt8] {
        do {
            return try Base64.decode(text, padding: .optional)
        } catch {
            throw .badEncoding
        }
    }

    /// A 16-byte block from padded or unpadded standard Base64.
    static func block(_ text: String) throws(SecretStorageError) -> AESBlock {
        let decoded = try bytes(text)
        do {
            return try AESBlock(decoded)
        } catch {
            throw .wrongIVLength(decoded.count)
        }
    }
}

/// Why a secret-storage operation failed.
package enum SecretStorageError: Error, Sendable, Equatable {
    /// A key of zero bytes.
    case emptyKey
    /// A passphrase iteration count outside 1 to 10,000,000.
    case iterationsOutOfRange(Int)
    /// A passphrase key length that is not a positive multiple of 8 up to 512 bits.
    case unsupportedBits(Int)
    /// A member is not standard Base64.
    case badEncoding
    /// The IV is not 16 bytes.
    case wrongIVLength(Int)
    /// The MAC does not match: wrong key, wrong secret name or altered data.
    case badMac
    /// AES or PBKDF2 failed.
    case cipher(CipherError)
}
