import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestTime
import Foundation
import Testing

/// Secret storage and the recovery-key representation against `ssss_driver.py`, the spec composed in Python
/// with pycryptodome (EI 4.1 level L3, weaker oracle: the driver is an independent reading of the spec, so a
/// misreading shared by both would pass).
@Suite(.serialized) struct SecretStorageInteropTests {
    /// For every secret name and key kind: the driver decrypts Fabric's ciphertexts, Fabric decrypts the
    /// driver's (also with padded Base64), both produce identical ciphertext and MAC for the same IV, every
    /// IV Fabric draws has bit 63 cleared, key checks agree both ways and fail for another key, a wrong name
    /// or an altered MAC is refused by both, and passphrase keys derive to the same bytes, including with
    /// the 500,000 iterations Fabric writes.
    @Test func ssssMatchesPythonDriver() async throws {
        // Arrange
        var generator = SplitMix64(seed: 0x555_0001)
        let names = ["m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing", "m.megolm_backup.v1", "org.example.grüße"]
        let keys = (0..<names.count).map { _ in SecretStorageKey.generate(using: &generator) }
        let secrets = names.indices.map { index in
            index == 4 ? RandomBytes.bytes(count: 1_000, using: &generator) : Array(Base64.encode(RandomBytes.bytes(count: 32, using: &generator)).utf8)
        }
        let encrypted = try zip(names, zip(keys, secrets)).map { name, pair in
            try SecretStorageCipher.encrypt(SecretBytes(pair.1), name: name, key: pair.0, using: &generator)
        }
        let checks = try keys.map { try SecretStorageCipher.keyCheck(for: $0, using: &generator) }
        let passphrases = [
            try SecretStoragePassphrase(salt: "MmMsAlty", iterations: 1_000),
            try SecretStoragePassphrase(salt: "Grüße-salt", iterations: 12_345, bits: 512),
            SecretStoragePassphrase.generate(using: &generator),
        ]
        let derived = try passphrases.map { try SecretStorageKey.derive(from: Passphrase("correct horse ünïcode"), parameters: $0) }

        // Act
        let observed = try await EIPeer.with(.ssssDriver) { driver in
            try await Self.observe(driver, names: names, keys: keys, secrets: secrets, encrypted: encrypted, checks: checks, passphrases: passphrases)
        }
        let fabricDecryptsDriver = try observed.driverCiphertexts.indices.map { index in
            try SecretStorageCipher.decrypt(
                try SecretStorageCiphertext(
                    ivBase64: encrypted[index].ivBase64 + "==", ciphertextBase64: observed.driverCiphertexts[index].ciphertext,
                    macBase64: observed.driverCiphertexts[index].mac),
                name: names[index], key: keys[index]
            ).revealed
        }
        let fabricRefusals = names.indices.map { index in
            Self.refusal { () throws(SecretStorageError) in
                try SecretStorageCipher.decrypt(encrypted[index], name: names[(index + 1) % names.count], key: keys[index])
            }
        }
        let fabricChecksDriver = try zip(keys, zip(checks, observed.driverCheckMacs)).map { key, pair in
            try SecretStorageCipher.verify(try SecretStorageKeyCheck(ivBase64: pair.0.ivBase64, macBase64: pair.1 + "="), key: key)
        }
        let fabricChecksOtherKey = try zip(keys, checks.reversed()).map { try SecretStorageCipher.verify($0.1, key: $0.0) }

        // Assert
        #expect(observed.driverDecryptsFabric == secrets)
        #expect(fabricDecryptsDriver == secrets)
        #expect(observed.driverCiphertexts.map(\.ciphertext) == encrypted.map(\.ciphertextBase64))
        #expect(observed.driverCiphertexts.map(\.mac) == encrypted.map(\.macBase64))
        #expect((encrypted.map(\.iv) + checks.map(\.iv)).allSatisfy { $0.bytes[8] & 0x80 == 0 })
        #expect(observed.driverCheckMacs == checks.map(\.macBase64))
        #expect(observed.driverAcceptsFabricChecks == Array(repeating: true, count: names.count))
        #expect(fabricChecksDriver == Array(repeating: .equal, count: names.count))
        #expect(fabricChecksOtherKey.filter { $0 == .equal }.count == 1)
        #expect(observed.driverAcceptsOtherKeyChecks.filter { $0 }.count == 1)
        #expect(fabricRefusals == Array(repeating: SecretStorageError.badMac, count: names.count))
        #expect(observed.driverRefusesWrongName == Array(repeating: false, count: names.count))
        #expect(observed.driverRefusesAlteredMac == Array(repeating: false, count: names.count))
        #expect(derived.map { Base64.encode($0.secret.revealed) } == observed.driverDerivedKeys)
        #expect(derived.map(\.secret.count) == [32, 64, 32])
    }

    /// One thousand random keys: Fabric's text equals the driver's, each decodes the other's text to the
    /// same key, every text is 48 base58 characters in twelve groups starting with `Es`, Fabric ignores any
    /// whitespace layout, and for crafted malformed texts (a character outside the alphabet, a missing or an
    /// extra character, a wrong prefix, a wrong parity byte, 34 key bytes) both refuse for the same reason.
    @Test func recoveryKeyRoundTrips1000Keys() async throws {
        // Arrange
        var generator = SplitMix64(seed: 0x4EC_0001)
        let keys = (0..<1_000).map { _ in SecretStorageKey.generate(using: &generator) }
        let fabricTexts = keys.map { $0.recoveryKey.revealForRecovery() }
        let sample = keys[7].secret.revealed
        let parity: ([UInt8]) -> UInt8 = { $0.reduce(0, ^) }
        let crafted: [[UInt8]] = [
            [0x8B, 0x02] + sample + [parity([0x8B, 0x02] + sample)],
            [0x8B, 0x01] + sample + [parity([0x8B, 0x01] + sample) ^ 0x01],
            [0x8B, 0x01] + sample.dropLast() + [parity([0x8B, 0x01] + sample.dropLast())],
            [0x8C, 0x01] + sample + [parity([0x8C, 0x01] + sample)],
        ]

        // Act
        let observed = try await EIPeer.with(.ssssDriver) { driver in
            try await Self.observeRecovery(driver, keys: keys, fabricTexts: fabricTexts, crafted: crafted)
        }
        let fabricDecodesDriver = try observed.driverTexts.map { try RecoveryKeyCodec.decode(RecoveryKeyText($0)).revealed }
        let layouts = try fabricTexts.prefix(50).map { text in
            let compact = text.filter { $0 != " " }
            return try [compact, text.replacingOccurrences(of: " ", with: "\n"), "  " + text.replacingOccurrences(of: " ", with: "\t") + "\r\n"]
                .map { try RecoveryKeyCodec.decode(RecoveryKeyText($0)).revealed }
        }
        let malformedTexts = observed.craftedTexts + Self.malformedVariants(of: fabricTexts[3])
        let fabricReasons = malformedTexts.map(Self.reason)

        // Assert
        #expect(fabricTexts == observed.driverTexts)
        #expect(observed.driverDecodesFabric == keys.map { Base64.encode($0.secret.revealed) })
        #expect(fabricDecodesDriver == keys.map { $0.secret.revealed })
        #expect(fabricTexts.allSatisfy { $0.hasPrefix("Es") && $0.filter { $0 != " " }.count == 48 && $0.split(separator: " ").count == 12 })
        #expect(layouts == keys.prefix(50).map { Array(repeating: $0.secret.revealed, count: 3) })
        #expect(fabricReasons == observed.driverReasons(for: malformedTexts))
        #expect(fabricReasons == ["prefix", "parity", "length", "prefix", "character", "character", "length", "length"])
    }

    /// One driver ciphertext.
    private struct DriverCiphertext: Sendable {
        /// Unpadded Base64 ciphertext.
        let ciphertext: String
        /// Unpadded Base64 MAC.
        let mac: String
    }

    /// What the driver observed for the secret-storage test.
    private struct Observation: Sendable {
        /// The driver's decryption of Fabric's ciphertexts.
        let driverDecryptsFabric: [[UInt8]]
        /// The driver's encryption under Fabric's IVs.
        let driverCiphertexts: [DriverCiphertext]
        /// The driver's key-check MACs for Fabric's check IVs.
        let driverCheckMacs: [String]
        /// The driver's verification of Fabric's key checks.
        let driverAcceptsFabricChecks: [Bool]
        /// The driver's verification of each key against the reversed list of checks.
        let driverAcceptsOtherKeyChecks: [Bool]
        /// The driver's decision on Fabric's ciphertext under the next name.
        let driverRefusesWrongName: [Bool]
        /// The driver's decision on Fabric's ciphertext with an altered MAC.
        let driverRefusesAlteredMac: [Bool]
        /// The driver's passphrase keys.
        let driverDerivedKeys: [String]
    }

    /// What the driver observed for the recovery-key test.
    private struct RecoveryObservation: Sendable {
        /// The driver's texts for the keys.
        let driverTexts: [String]
        /// The driver's decoding of Fabric's texts, as Base64.
        let driverDecodesFabric: [String]
        /// The crafted byte strings in base58.
        let craftedTexts: [String]
        /// The driver's reasons for refusing texts, by text.
        let refusals: [String: String]

        /// The driver's reason for each text, or `accepted`.
        func driverReasons(for texts: [String]) -> [String] {
            texts.map { refusals[$0] ?? "missing" }
        }
    }

    /// Runs the secret-storage commands.
    private static func observe(
        _ driver: EIPeer, names: [String], keys: [SecretStorageKey], secrets: [[UInt8]], encrypted: [SecretStorageCiphertext],
        checks: [SecretStorageKeyCheck], passphrases: [SecretStoragePassphrase]
    ) async throws -> Observation {
        let keyText = keys.map { JSONValue.string(Base64.encode($0.secret.revealed)) }
        let decryptRequest: (Int, String, String) -> JSONValue = { index, name, mac in
            [
                "key": keyText[index], "name": .string(name), "iv": .string(encrypted[index].ivBase64),
                "ciphertext": .string(encrypted[index].ciphertextBase64), "mac": .string(mac),
            ]
        }
        let decrypted = try await driver.many("decrypt_secret", names.indices.map { decryptRequest($0, names[$0], encrypted[$0].macBase64) })
            .map { try Base64.decode(try $0.member("plaintext").string()) }
        let reencrypted = try await driver.many(
            "encrypt_secret",
            names.indices.map {
                ["key": keyText[$0], "name": .string(names[$0]), "iv": .string(encrypted[$0].ivBase64), "plaintext": .string(Base64.encode(secrets[$0]))]
            }
        ).map { DriverCiphertext(ciphertext: try $0.member("ciphertext").string(), mac: try $0.member("mac").string()) }
        let checkMacs = try await driver.many("key_check", checks.indices.map { ["key": keyText[$0], "iv": .string(checks[$0].ivBase64)] })
            .map { try $0.member("mac").string() }
        let acceptsChecks = try await driver.many(
            "verify_key_check", checks.indices.map { ["key": keyText[$0], "iv": .string(checks[$0].ivBase64), "mac": .string(checks[$0].macBase64)] }
        ).map { try $0.accepted() }
        let reversed = Array(checks.reversed())
        let acceptsOther = try await driver.many(
            "verify_key_check", reversed.indices.map { ["key": keyText[$0], "iv": .string(reversed[$0].ivBase64), "mac": .string(reversed[$0].macBase64)] }
        ).map { try $0.accepted() }
        let wrongName = try await driver.many(
            "decrypt_secret", names.indices.map { decryptRequest($0, names[($0 + 1) % names.count], encrypted[$0].macBase64) }
        ).map { try $0.accepted() }
        let alteredMac = try await driver.many(
            "decrypt_secret", names.indices.map { decryptRequest($0, names[$0], Base64.encode(encrypted[$0].mac.map { $0 ^ 0x01 })) }
        ).map { try $0.accepted() }
        let derivedKeys = try await driver.many(
            "derive_key",
            passphrases.map {
                ["passphrase": "correct horse ünïcode", "salt": .string($0.salt), "iterations": .number(JSONNumber($0.iterations)), "bits": .number(JSONNumber($0.bits))]
            }
        ).map { try $0.member("key").string() }
        return Observation(
            driverDecryptsFabric: decrypted, driverCiphertexts: reencrypted, driverCheckMacs: checkMacs, driverAcceptsFabricChecks: acceptsChecks,
            driverAcceptsOtherKeyChecks: acceptsOther, driverRefusesWrongName: wrongName, driverRefusesAlteredMac: alteredMac,
            driverDerivedKeys: derivedKeys)
    }

    /// Runs the recovery-key commands.
    private static func observeRecovery(_ driver: EIPeer, keys: [SecretStorageKey], fabricTexts: [String], crafted: [[UInt8]]) async throws
        -> RecoveryObservation
    {
        let texts = try await driver.many("recovery_encode", keys.map { ["key": .string(Base64.encode($0.secret.revealed))] })
            .map { try $0.member("text").string() }
        let decoded = try await driver.many("recovery_decode", fabricTexts.map { ["text": .string($0)] }).map { try $0.member("key").string() }
        let craftedTexts = try await driver.many("base58_encode", crafted.map { ["bytes": .string(Base64.encode($0))] })
            .map { try $0.member("text").string() }
        let malformed = craftedTexts + malformedVariants(of: fabricTexts[3])
        let reasons = try await driver.many("recovery_decode", malformed.map { ["text": .string($0)] })
            .map { result in try result.accepted() ? "accepted" : try result.member("error").string() }
        return RecoveryObservation(
            driverTexts: texts, driverDecodesFabric: decoded, craftedTexts: craftedTexts,
            refusals: Dictionary(zip(malformed, reasons), uniquingKeysWith: { first, _ in first }))
    }

    /// Texts spoiled by hand: an `0` and an `l` (outside the alphabet), the last group removed, one
    /// character appended.
    private static func malformedVariants(of text: String) -> [String] {
        ["0" + text.dropFirst(), String(text.dropLast()) + "l", String(text.dropLast(5)), text + "z"]
    }

    /// Fabric's refusal reason in the driver's words.
    private static func reason(_ text: String) -> String {
        do {
            _ = try RecoveryKeyCodec.decode(RecoveryKeyText(text))
            return "accepted"
        } catch {
            return switch error {
            case .invalidCharacter: "character"
            case .wrongLength: "length"
            case .wrongPrefix: "prefix"
            case .wrongParity: "parity"
            }
        }
    }

    /// The secret-storage error a decryption threw, or nil when it succeeded.
    private static func refusal(_ operation: () throws(SecretStorageError) -> SecretBytes) -> SecretStorageError? {
        do {
            _ = try operation()
            return nil
        } catch {
            return error
        }
    }
}
