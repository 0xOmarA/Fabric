import FabricCore
import FabricCrypto
import FabricTestTime
import Testing

/// Secret storage, the key representation and the backup key's local rules (weaker oracle: Fabric's own
/// round trips and refusals; agreement with an independent composition of the spec is
/// `SecretStorageInteropTests`, with vodozemac `BackupCipherInteropTests`).
struct SecretStorageTests {
    /// Passphrase parameters a hostile key description could carry are refused before any PBKDF2 runs:
    /// zero or more than 10,000,000 iterations, and key lengths that are zero, not whole bytes or over 512
    /// bits; the limits themselves are accepted.
    @Test func passphraseParametersOutsideTheLimitsAreRefused() {
        // Arrange
        let cases: [(iterations: Int, bits: Int)] = [(0, 256), (10_000_001, 256), (1, 0), (1, 255), (1, 520), (10_000_000, 512), (1, 8)]

        // Act
        let outcomes = cases.map { parameters in Self.refusal(iterations: parameters.iterations, bits: parameters.bits) }
        let expected: [SecretStorageError?] = [
            .iterationsOutOfRange(0), .iterationsOutOfRange(10_000_001), .unsupportedBits(0), .unsupportedBits(255), .unsupportedBits(520), nil, nil,
        ]

        // Assert
        #expect(outcomes == expected)
    }

    /// A secret decrypts under its key and name only: another key, another name, a MAC cut to 31 bytes and
    /// a flipped ciphertext bit are all `badMac`, and an IV of 15 bytes is refused when parsed.
    @Test func secretDecryptsOnlyUnderItsKeyNameAndFullMac() throws {
        // Arrange
        var generator = SplitMix64(seed: 0x55_5001)
        let key = SecretStorageKey.generate(using: &generator)
        let other = SecretStorageKey.generate(using: &generator)
        let secret = SecretBytes(Array("cross-signing private key".utf8))
        let stored = try SecretStorageCipher.encrypt(secret, name: "m.cross_signing.master", key: key, using: &generator)
        let shortMac = try SecretStorageCiphertext(
            ivBase64: stored.ivBase64, ciphertextBase64: stored.ciphertextBase64, macBase64: Base64.encode(Array(stored.mac.prefix(31))))
        let flipped = try SecretStorageCiphertext(
            ivBase64: stored.ivBase64, ciphertextBase64: Base64.encode([stored.ciphertext[0] ^ 1] + stored.ciphertext.dropFirst()),
            macBase64: stored.macBase64)

        // Act
        let plaintext = try SecretStorageCipher.decrypt(stored, name: "m.cross_signing.master", key: key).revealed
        let refusals = [
            Self.failure { () throws(SecretStorageError) in try SecretStorageCipher.decrypt(stored, name: "m.cross_signing.master", key: other) },
            Self.failure { () throws(SecretStorageError) in try SecretStorageCipher.decrypt(stored, name: "m.cross_signing.self_signing", key: key) },
            Self.failure { () throws(SecretStorageError) in try SecretStorageCipher.decrypt(shortMac, name: "m.cross_signing.master", key: key) },
            Self.failure { () throws(SecretStorageError) in try SecretStorageCipher.decrypt(flipped, name: "m.cross_signing.master", key: key) },
        ]
        let shortIV = Self.failure { () throws(SecretStorageError) in
            _ = try SecretStorageCiphertext(ivBase64: Base64.encode(Array(repeating: 0, count: 15)), ciphertextBase64: "AAAA", macBase64: "AAAA")
            return secret
        }

        // Assert
        #expect(plaintext == Array("cross-signing private key".utf8))
        #expect(refusals == [.badMac, .badMac, .badMac, .badMac])
        #expect(shortIV == .wrongIVLength(15))
    }

    /// A generated key's recovery key decodes to the same key and checks against the key description made
    /// for it; a backup key's representation round-trips and derives the same public key.
    @Test func recoveryAndBackupKeyRepresentationsRoundTrip() throws {
        // Arrange
        var generator = SplitMix64(seed: 0x4EC_5001)
        let key = SecretStorageKey.generate(using: &generator)
        let backupKey = try BackupPrivateKey.generate(using: &generator)
        let check = try SecretStorageCipher.keyCheck(for: key, using: &generator)

        // Act
        let decoded = try SecretStorageKey(recoveryKey: key.recoveryKey)
        let backupDecoded = try BackupPrivateKey(representation: backupKey.representation)
        let verdict = try SecretStorageCipher.verify(check, key: decoded)

        // Assert
        #expect(decoded.secret.revealed == key.secret.revealed)
        #expect(verdict == .equal)
        #expect(backupDecoded.publicKey == backupKey.publicKey)
        #expect(backupDecoded.key.secret.revealed == backupKey.key.secret.revealed)
    }

    /// Why passphrase parameters are refused, or nil when they are accepted.
    private static func refusal(iterations: Int, bits: Int) -> SecretStorageError? {
        do {
            _ = try SecretStoragePassphrase(salt: "salt", iterations: iterations, bits: bits)
            return nil
        } catch {
            return error
        }
    }

    /// The error an operation threw, or nil when it succeeded.
    private static func failure(_ operation: () throws(SecretStorageError) -> SecretBytes) -> SecretStorageError? {
        do {
            _ = try operation()
            return nil
        } catch {
            return error
        }
    }
}
