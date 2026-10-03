package import FabricCore

/// The `m.megolm_backup.v1.curve25519-aes-sha2` cipher of `session_data` (spec "Server-side key backups";
/// EI 1.3, 1.27).
///
/// Encryption agrees a fresh ephemeral Curve25519 key with the backup's public key, derives 80 bytes with
/// HKDF-SHA-256 (32 zero bytes of salt, empty info) into an AES-256 key, a MAC key and an IV, encrypts the
/// JSON with AES-256-CBC and PKCS#7, and sends as `mac` the first 8 bytes of HMAC-SHA-256 over the empty
/// string: libolm's bug, kept by every implementation (S11), so the MAC authenticates nothing beyond the
/// key derivation. Decryption decides exactly as vodozemac's `PkDecryption` does, which the interop test
/// checks case by case: a non-contributory ephemeral key, a MAC that is not a 1-to-32-byte prefix of the
/// expected tag, and malformed padding are refused.
///
/// ```swift
/// let sessionData = try BackupCipher.encrypt(backedUpSessionJSON, for: backupPublicKey)
/// let plaintext = try BackupCipher.decrypt(sessionData, with: backupKey)
/// ```
package enum BackupCipher {
    /// Encrypts `plaintext` for the backup's public key with an ephemeral key from the system CSPRNG.
    package static func encrypt(_ plaintext: SecretBytes, for recipient: Curve25519PublicKey) throws(BackupCipherError)
        -> BackupCiphertext
    {
        var generator = SystemRandomNumberGenerator()
        return try encrypt(plaintext, for: recipient, using: &generator)
    }

    /// Encrypts with an ephemeral key drawn from `generator`.
    package static func encrypt(
        _ plaintext: SecretBytes, for recipient: Curve25519PublicKey, using generator: inout some RandomNumberGenerator
    ) throws(BackupCipherError) -> BackupCiphertext {
        let ephemeral: Curve25519PrivateKey
        do {
            ephemeral = try Curve25519PrivateKey.generate(using: &generator)
        } catch {
            throw .invalidKey(error)
        }
        let keys = try BackupKeys(ours: ephemeral, theirs: recipient)
        do {
            let ciphertext = try plaintext.withSecretBytes { bytes throws(CipherError) in
                try AESCBC.encrypt(key: keys.aes, iv: keys.iv, plaintext: bytes)
            }
            return BackupCiphertext(ephemeral: ephemeral.publicKey, ciphertext: ciphertext, mac: keys.emptyStringMac)
        } catch {
            throw .cipher(error)
        }
    }

    /// Decrypts `session_data` with the backup's private key.
    package static func decrypt(_ message: BackupCiphertext, with key: BackupPrivateKey) throws(BackupCipherError)
        -> SecretBytes
    {
        let keys = try BackupKeys(ours: key.key, theirs: message.ephemeral)
        guard HMACSHA256.verify(message.mac, key: keys.mac, message: []) == .equal else {
            throw .badMac
        }
        do {
            return try AESCBC.decrypt(key: keys.aes, iv: keys.iv, ciphertext: message.ciphertext)
        } catch {
            throw .cipher(error)
        }
    }
}

/// The keys HKDF derives from one agreement.
private struct BackupKeys {
    /// The AES-256 key: bytes 0 to 31.
    let aes: AES256Key
    /// The HMAC key: bytes 32 to 63.
    let mac: SecretBytes
    /// The CBC IV: bytes 64 to 79.
    let iv: AESBlock

    /// The length of the truncated MAC that is sent.
    static let macLength = 8

    /// Agrees and derives; an all-zero agreement is refused before any key exists.
    init(ours: Curve25519PrivateKey, theirs: Curve25519PublicKey) throws(BackupCipherError) {
        let shared: SecretBytes
        do {
            shared = try KeyAgreement.agree(ours, theirs)
        } catch {
            throw .nonContributoryKey
        }
        let derived = HKDF.sha256(input: shared, salt: .zero, info: [], length: .cipherKeys)
        do {
            aes = try AES256Key(derived.withSecretBytes { SecretBytes(Array($0.prefix(32))) })
            iv = try AESBlock(derived.withSecretBytes { Array($0.dropFirst(64)) })
        } catch {
            throw .cipher(error)
        }
        mac = derived.withSecretBytes { SecretBytes(Array($0.dropFirst(32).prefix(32))) }
    }

    /// The first 8 bytes of HMAC-SHA-256 over the empty string (S11).
    var emptyStringMac: [UInt8] {
        Array(HMACSHA256.tag(key: mac, message: []).prefix(Self.macLength))
    }
}

/// The backup decryption key: a Curve25519 private key whose public half is the version's
/// `auth_data.public_key`.
///
/// Unloggable (backbone 7.3, EI E10). It reaches Fabric from secret storage (`m.megolm_backup.v1`, the key
/// as unpadded Base64), from secret sharing or typed by the user in the spec's key representation.
package struct BackupPrivateKey: Sendable, CustomReflectable {
    /// The private key.
    package let key: Curve25519PrivateKey

    /// Wraps the 32 private bytes.
    package init(secret: SecretBytes) throws(BackupCipherError) {
        do {
            key = try Curve25519PrivateKey(secret: secret)
        } catch {
            throw .invalidKey(error)
        }
    }

    /// Decodes a typed backup key in the spec's key representation.
    package init(representation: RecoveryKeyText) throws(BackupCipherError) {
        let secret: SecretBytes
        do {
            secret = try RecoveryKeyCodec.decode(representation)
        } catch {
            throw .malformedRepresentation(error)
        }
        try self.init(secret: secret)
    }

    /// A fresh key from the system CSPRNG, for a new backup version.
    package static func generate() throws(BackupCipherError) -> BackupPrivateKey {
        var generator = SystemRandomNumberGenerator()
        return try generate(using: &generator)
    }

    /// A fresh key drawn from `generator`.
    package static func generate(using generator: inout some RandomNumberGenerator) throws(BackupCipherError)
        -> BackupPrivateKey
    {
        try BackupPrivateKey(secret: RandomBytes.secret(count: Curve25519PublicKey.length, using: &generator))
    }

    /// The public key a version's `auth_data` must name for this key to open it.
    package var publicKey: Curve25519PublicKey { key.publicKey }

    /// The key in the spec's representation, for showing it to the user.
    package var representation: RecoveryKeyText { RecoveryKeyCodec.encode(key.secret) }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The `ephemeral`, `ciphertext` and `mac` of one backed-up session's `session_data`.
package struct BackupCiphertext: Sendable, Equatable {
    /// The sender's ephemeral public key.
    package let ephemeral: Curve25519PublicKey
    /// The AES-256-CBC ciphertext.
    package let ciphertext: [UInt8]
    /// The truncated MAC (8 bytes when Fabric writes it).
    package let mac: [UInt8]

    /// Parts produced by `BackupCipher.encrypt`.
    init(ephemeral: Curve25519PublicKey, ciphertext: [UInt8], mac: [UInt8]) {
        self.ephemeral = ephemeral
        self.ciphertext = ciphertext
        self.mac = mac
    }

    /// Decodes the strings of `session_data`, each padded or unpadded standard Base64, as vodozemac's
    /// `Message.from_base64` accepts them.
    package init(ephemeralBase64: String, ciphertextBase64: String, macBase64: String) throws(BackupCipherError) {
        do {
            ephemeral = try Curve25519PublicKey(base64: ephemeralBase64)
        } catch {
            throw .invalidKey(error)
        }
        do {
            ciphertext = try Base64.decode(ciphertextBase64)
            mac = try Base64.decode(macBase64)
        } catch {
            throw .badEncoding
        }
    }

    /// The `ephemeral` member as unpadded Base64.
    package var ephemeralBase64: String { ephemeral.base64 }
    /// The `ciphertext` member as unpadded Base64.
    package var ciphertextBase64: String { Base64.encode(ciphertext) }
    /// The `mac` member as unpadded Base64.
    package var macBase64: String { Base64.encode(mac) }
}

/// Why backup encryption or decryption failed.
package enum BackupCipherError: Error, Sendable, Equatable {
    /// A key has the wrong length or is a low-order point.
    case invalidKey(KeyValidationError)
    /// A typed backup key is not in the spec's representation.
    case malformedRepresentation(RecoveryKeyFormatError)
    /// The agreement with the ephemeral key is all zero.
    case nonContributoryKey
    /// The ciphertext or MAC is not standard Base64.
    case badEncoding
    /// The MAC is empty, longer than 32 bytes or not a prefix of the expected tag.
    case badMac
    /// AES failed: a ciphertext that is empty or not whole blocks, or malformed padding.
    case cipher(CipherError)
}
