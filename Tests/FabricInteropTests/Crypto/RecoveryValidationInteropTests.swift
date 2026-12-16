import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricTestTime
import Foundation
import Testing

/// The recovery check of EI 1.25 (backup report mode 8) against secret-storage data and recovery keys made by
/// `ssss_driver.py`, the spec composed in Python (EI 4.1 level L3, weaker oracle: the driver is an independent
/// reading of the spec, so a misreading shared by both would pass).
@Suite(.serialized) struct RecoveryValidationInteropTests {
    /// A recovery key the driver encoded is accepted however it is typed (as shown, without spaces, broken over
    /// lines, surrounded by tabs and spaces), against a description whose check the driver made with unpadded or
    /// padded Base64, against a description without a check when a secret the driver encrypted under that key
    /// opens, and by the spec's rule when no secret exists; a passphrase derives the described key. A key that
    /// opens nothing is `wrongKey`, a valid key that is not the default is `validButSecretsUseOtherKey`, text
    /// with a character outside the alphabet or a wrong parity byte is `malformed` with its reason, and data not
    /// yet loaded is `notLoaded`.
    @Test func recoveryKeyVariantsAccepted() async throws {
        // Arrange
        var generator = SplitMix64(seed: 0x8B01_0001)
        let key = Base64.encode(RandomBytes.bytes(count: 32, using: &generator))
        let other = Base64.encode(RandomBytes.bytes(count: 32, using: &generator))
        let iv = Self.clearedIV(using: &generator)
        let made = try await EIPeer.with(.ssssDriver) { driver in
            try await DriverMaterial.make(driver, key: key, other: other, iv: iv)
        }
        let id = try SecretStorageKeyId("DefaultKeyId")
        let otherId = try SecretStorageKeyId("OtherKeyId")
        let checked = Self.contents(defaultId: id, descriptions: [id: Self.description(iv: Base64.encode(iv), mac: made.check)])
        let padded = Self.contents(defaultId: id, descriptions: [id: Self.description(iv: Base64.encode(iv) + "==", mac: made.check + "=")])
        let unchecked = Self.contents(defaultId: id, descriptions: [id: Self.description(iv: nil, mac: nil)], master: [id: made.masterEntry])
        let noSecret = Self.contents(defaultId: id, descriptions: [id: Self.description(iv: nil, mac: nil)])
        let foreignSecret = Self.contents(defaultId: id, descriptions: [id: Self.description(iv: nil, mac: nil)], master: [id: made.foreignEntry])
        let passphrase = Self.contents(
            defaultId: id,
            descriptions: [
                id: SecretStorageKeyDescription(
                    algorithm: .aesHmacSha2V1, passphrase: FabricProtocol.SecretStoragePassphrase(algorithm: .pbkdf2, salt: "salt-ünï", iterations: 1_000),
                    iv: Base64.encode(iv), mac: made.passphraseCheck)
            ])
        let twoKeys = Self.contents(
            defaultId: id,
            descriptions: [id: Self.description(iv: Base64.encode(iv), mac: made.otherCheck), otherId: Self.description(iv: Base64.encode(iv), mac: made.check)])
        let compact = made.recoveryKey.replacingOccurrences(of: " ", with: "")
        let typed = [
            made.recoveryKey, compact, stride(from: 0, to: compact.count, by: 12).map { String(compact.dropFirst($0).prefix(12)) }.joined(separator: "\n"),
            "\t  \(made.recoveryKey) \n",
        ]

        // Act
        let variants = typed.map { RecoveryValidator.validate(.recoveryKey(RecoveryKeyText($0)), against: checked, load: .loaded) }
        let paddedCheck = RecoveryValidator.validate(.recoveryKey(RecoveryKeyText(compact)), against: padded, load: .loaded)
        let openedSecret = RecoveryValidator.validate(.recoveryKey(RecoveryKeyText(compact)), against: unchecked, load: .loaded)
        let specRule = RecoveryValidator.validate(.recoveryKey(RecoveryKeyText(compact)), against: noSecret, load: .loaded)
        let unopenedSecret = RecoveryValidator.validate(.recoveryKey(RecoveryKeyText(compact)), against: foreignSecret, load: .loaded)
        let derived = RecoveryValidator.validate(.passphrase(Passphrase("correct horse ünïcode")), against: passphrase, load: .loaded)
        let wrong = RecoveryValidator.validate(.recoveryKey(RecoveryKeyText(made.otherRecoveryKey)), against: checked, load: .loaded)
        let nonDefault = RecoveryValidator.validate(.recoveryKey(RecoveryKeyText(compact)), against: twoKeys, load: .loaded)
        let badCharacter = RecoveryValidator.validate(.recoveryKey(RecoveryKeyText("0" + compact.dropFirst())), against: checked, load: .loaded)
        let badParity = RecoveryValidator.validate(.recoveryKey(RecoveryKeyText(made.badParityKey)), against: checked, load: .loaded)
        let notLoaded = RecoveryValidator.validate(.recoveryKey(RecoveryKeyText(compact)), against: checked, load: .notLoaded)

        // Assert
        #expect(made.recoveryKey.hasPrefix("Es"))
        #expect(variants == Array(repeating: .valid(id), count: typed.count))
        #expect(paddedCheck == .valid(id))
        #expect(openedSecret == .valid(id))
        #expect(specRule == .valid(id))
        #expect(unopenedSecret == .wrongKey)
        #expect(derived == .valid(id))
        #expect(wrong == .wrongKey)
        #expect(nonDefault == .validButSecretsUseOtherKey(otherId))
        #expect(badCharacter == .malformed(.invalidCharacter))
        #expect(badParity == .malformed(.wrongParity))
        #expect(notLoaded == .notLoaded)
    }

    /// Secret storage with `defaultId` as the default, `descriptions`, and `master`'s entries.
    private static func contents(
        defaultId: SecretStorageKeyId, descriptions: [SecretStorageKeyId: SecretStorageKeyDescription],
        master: [SecretStorageKeyId: EncryptedSecret] = [:]
    ) -> SecretStorageContents {
        SecretStorageContents(
            defaultKey: .key(defaultId), descriptions: descriptions.mapValues { .described($0) },
            secrets: [.crossSigningMaster: SecretEntries(entries: master.mapValues { .copy($0) })])
    }

    /// A description of the spec's algorithm with the given check.
    private static func description(iv: String?, mac: String?) -> SecretStorageKeyDescription {
        SecretStorageKeyDescription(algorithm: .aesHmacSha2V1, iv: iv, mac: mac)
    }

    /// Sixteen random bytes with bit 63 cleared, as the spec asks of IVs.
    private static func clearedIV(using generator: inout SplitMix64) -> [UInt8] {
        var iv = RandomBytes.bytes(count: 16, using: &generator)
        iv[8] &= 0x7F
        return iv
    }
}

/// What the driver made for the recovery check.
private struct DriverMaterial: Sendable {
    /// The driver's recovery key text for the key, with its spaces.
    let recoveryKey: String
    /// The driver's recovery key text for another key.
    let otherRecoveryKey: String
    /// A recovery-key-shaped text whose parity byte is wrong.
    let badParityKey: String
    /// The key check MAC of the key for the IV.
    let check: String
    /// The key check MAC of the other key for the IV.
    let otherCheck: String
    /// The key check MAC of the key the passphrase derives.
    let passphraseCheck: String
    /// A master secret the driver encrypted under the key.
    let masterEntry: EncryptedSecret
    /// A master secret the driver encrypted under the other key.
    let foreignEntry: EncryptedSecret

    /// Asks the driver for every piece.
    static func make(_ driver: EIPeer, key: String, other: String, iv: [UInt8]) async throws -> DriverMaterial {
        let ivText = Base64.encode(iv)
        let derived = try await driver.send(
            "derive_key", ["passphrase": "correct horse ünïcode", "salt": "salt-ünï", "iterations": 1_000]).decode(String.self, at: "key")
        let bytes = [0x8B, 0x01] + Array(Data(base64Encoded: key + "=") ?? Data())
        let parity = bytes.reduce(UInt8(0)) { $0 ^ $1 }
        let badParity = try await driver.send("base58_encode", ["bytes": .string(Base64.encode(bytes + [parity ^ 0x01]))]).decode(String.self, at: "text")
        return DriverMaterial(
            recoveryKey: try await driver.send("recovery_encode", ["key": .string(key)]).decode(String.self, at: "text"),
            otherRecoveryKey: try await driver.send("recovery_encode", ["key": .string(other)]).decode(String.self, at: "text"), badParityKey: badParity,
            check: try await driver.send("key_check", ["key": .string(key), "iv": .string(ivText)]).decode(String.self, at: "mac"),
            otherCheck: try await driver.send("key_check", ["key": .string(other), "iv": .string(ivText)]).decode(String.self, at: "mac"),
            passphraseCheck: try await driver.send("key_check", ["key": .string(derived), "iv": .string(ivText)]).decode(String.self, at: "mac"),
            masterEntry: try await entry(driver, key: key, iv: ivText), foreignEntry: try await entry(driver, key: other, iv: ivText))
    }

    /// A master secret (the Base64 of 32 bytes) the driver encrypted under `key`.
    private static func entry(_ driver: EIPeer, key: String, iv: String) async throws -> EncryptedSecret {
        let plaintext = Base64.encode(Array(Base64.encode(Array(repeating: 7, count: 32)).utf8))
        let sealed = try await driver.send("encrypt_secret", ["key": .string(key), "name": "m.cross_signing.master", "iv": .string(iv), "plaintext": .string(plaintext)])
        return EncryptedSecret(keyId: "", iv: iv, ciphertext: try sealed.decode(String.self, at: "ciphertext"), mac: try sealed.decode(String.self, at: "mac"))
    }
}
