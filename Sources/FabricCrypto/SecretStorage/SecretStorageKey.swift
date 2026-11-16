package import FabricCore

/// A secret-storage key (`m.secret_storage.v1.aes-hmac-sha2`; spec "Secrets", EI 1.25): the key a recovery
/// key encodes, or the key a passphrase derives.
///
/// Unloggable (backbone 7.3, EI E10): the bytes stay in `SecretBytes`, the mirror is empty, and the type has
/// no printable or `Encodable` conformance. EI keeps a validated key only in the running identity
/// operation's sealed material.
///
/// ```swift
/// let key = try SecretStorageKey(recoveryKey: typed)
/// let secret = try SecretStorageCipher.decrypt(stored, name: "m.cross_signing.master", key: key)
/// ```
package struct SecretStorageKey: Sendable, CustomReflectable {
    /// The key bytes: 32 for generated and recovery keys, `bits / 8` for a passphrase key.
    package let secret: SecretBytes

    /// The length of a generated key.
    package static let generatedLength = 32

    /// Wraps key bytes; an empty key is refused.
    package init(_ secret: SecretBytes) throws(SecretStorageError) {
        guard secret.count > 0 else {
            throw .emptyKey
        }
        self.secret = secret
    }

    /// Decodes a recovery key as the user typed it (whitespace ignored).
    package init(recoveryKey: RecoveryKeyText) throws(RecoveryKeyFormatError) {
        secret = try RecoveryKeyCodec.decode(recoveryKey)
    }

    /// Whether `recoveryKey` encodes this key (whitespace ignored), compared in constant time; a text that is not a
    /// well-formed recovery key encodes none.
    package func isEncoded(by recoveryKey: RecoveryKeyText) -> Bool {
        guard let other = try? RecoveryKeyCodec.decode(recoveryKey) else {
            return false
        }
        return secret.withSecretBytes { mine in
            other.withSecretBytes { theirs in
                guard mine.count == theirs.count else {
                    return false
                }
                return zip(mine, theirs).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
            }
        }
    }

    /// A fresh 32-byte key from the system CSPRNG.
    package static func generate() -> SecretStorageKey {
        var generator = SystemRandomNumberGenerator()
        return generate(using: &generator)
    }

    /// A fresh 32-byte key drawn from `generator`.
    package static func generate(using generator: inout some RandomNumberGenerator) -> SecretStorageKey {
        SecretStorageKey(checked: RandomBytes.secret(count: generatedLength, using: &generator))
    }

    /// Derives the key a passphrase stands for under a key description's `m.pbkdf2` parameters: PBKDF2 with
    /// HMAC-SHA-512 over the passphrase's UTF-8 bytes and the salt's UTF-8 bytes. CPU-bound for up to
    /// 10,000,000 iterations, so callers run it off the main thread (EI 1.25).
    package static func derive(from passphrase: Passphrase, parameters: SecretStoragePassphrase) throws(SecretStorageError)
        -> SecretStorageKey
    {
        do {
            let derived = try PBKDF2.sha512(
                password: SecretBytes(Array(passphrase.revealForAuthentication().utf8)), salt: Array(parameters.salt.utf8),
                rounds: try PBKDF2Rounds(parameters.iterations), length: parameters.bits / 8)
            return SecretStorageKey(checked: derived)
        } catch {
            throw .cipher(error)
        }
    }

    /// The recovery key the user is shown: the spec's base58 representation, a space after every four
    /// characters.
    package var recoveryKey: RecoveryKeyText {
        RecoveryKeyCodec.encode(secret)
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }

    /// Wraps bytes known to be non-empty.
    private init(checked secret: SecretBytes) {
        self.secret = secret
    }
}

/// The `m.pbkdf2` parameters of a key description's `passphrase` property, validated so a hostile
/// description cannot stall the app or ask for an impossible key (EI 1.25).
package struct SecretStoragePassphrase: Sendable, Equatable {
    /// The salt, used as its UTF-8 bytes.
    package let salt: String
    /// The PBKDF2 iteration count, 1 to `maximumIterations`.
    package let iterations: Int
    /// The key length in bits: a positive multiple of 8, at most `maximumBits`.
    package let bits: Int

    /// The largest iteration count accepted (500,000 cost 153 ms on the reference machine, EI B1).
    package static let maximumIterations = 10_000_000
    /// The iteration count Fabric writes into new key descriptions.
    package static let generatedIterations = 500_000
    /// The largest key length accepted.
    package static let maximumBits = 512
    /// The key length when the description has no `bits`.
    package static let defaultBits = 256

    /// Validates parameters read from a key description.
    package init(salt: String, iterations: Int, bits: Int = SecretStoragePassphrase.defaultBits) throws(SecretStorageError) {
        guard (1...Self.maximumIterations).contains(iterations) else {
            throw .iterationsOutOfRange(iterations)
        }
        guard bits > 0, bits % 8 == 0, bits <= Self.maximumBits else {
            throw .unsupportedBits(bits)
        }
        self.salt = salt
        self.iterations = iterations
        self.bits = bits
    }

    /// Parameters for a new passphrase key: a 32-character random alphanumeric salt, 500,000 iterations and
    /// 256 bits.
    package static func generate(using generator: inout some RandomNumberGenerator) -> SecretStoragePassphrase {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        let salt = String((0..<32).map { _ in alphabet[Int(generator.next(upperBound: UInt64(alphabet.count)))] })
        return SecretStoragePassphrase(checkedSalt: salt)
    }

    /// Generated parameters with the defaults.
    private init(checkedSalt salt: String) {
        self.salt = salt
        iterations = Self.generatedIterations
        bits = Self.defaultBits
    }
}
