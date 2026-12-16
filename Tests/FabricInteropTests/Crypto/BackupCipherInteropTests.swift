import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestTime
import Testing

/// The backup cipher `m.megolm_backup.v1.curve25519-aes-sha2` between Fabric and vodozemac 0.10's
/// `PkEncryption` and `PkDecryption` (EI 4.1 level L2).
@Suite(.serialized) struct BackupCipherInteropTests {
    /// vodozemac encrypts for Fabric's backup key and Fabric decrypts every plaintext; Fabric encrypts for a
    /// key vodozemac holds and vodozemac decrypts; a key vodozemac generated derives the same public key in
    /// Fabric; and for crafted `session_data` (truncated, extended and altered MACs, padding that is wrong
    /// in each way PKCS#7 can be, ciphertexts of the wrong length, low-order and short ephemeral keys,
    /// padded and URL-safe Base64) Fabric accepts exactly what vodozemac accepts, with the same plaintext.
    @Test func backupCipherBothDirectionsWithVodozemacPk() async throws {
        // Arrange
        var generator = SplitMix64(seed: 0xBAC_0001)
        let fabricKey = try BackupPrivateKey.generate(using: &generator)
        let sharedKey = try BackupPrivateKey.generate(using: &generator)
        let plaintexts: [[UInt8]] = [[], [0x7B], Array(repeating: 0x41, count: 15), Array(repeating: 0x42, count: 16), Array(repeating: 0x43, count: 17)]
            + [Array(#"{"algorithm":"m.megolm.v1.aes-sha2","sender_key":"abc","session_key":"AQAAAA","forwarding_curve25519_key_chain":[]}"#.utf8)]
            + [RandomBytes.bytes(count: 3_000, using: &generator)]
        let ephemeral = try Curve25519PrivateKey.generate(using: &generator)
        let crafted = try Self.craftedCases(recipient: sharedKey.publicKey, ephemeral: ephemeral, generator: &generator)

        // Act
        let observed = try await EIPeer.with(.vodozemac) { oracle in
            try await Self.observe(oracle, fabricKey: fabricKey, sharedKey: sharedKey, plaintexts: plaintexts, crafted: crafted)
        }
        let fabricDecisions = crafted.map { message in
            Decision.of {
                try BackupCipher.decrypt(
                    try BackupCiphertext(ephemeralBase64: message.ephemeral, ciphertextBase64: message.ciphertext, macBase64: message.mac),
                    with: sharedKey
                ).revealed
            }
        }

        // Assert
        #expect(observed.fabricDecrypted == plaintexts.map { Decision.accepted($0) })
        #expect(observed.vodozemacDecrypted == plaintexts.map { Decision.accepted($0) })
        #expect(observed.derivedPublicKeyMatches)
        #expect(fabricDecisions == observed.craftedDecisions)
        #expect(crafted.map(\.name) == Self.caseNames)
        #expect(zip(Self.caseNames, fabricDecisions).filter { $0.1 != .refused }.map(\.0) == Self.acceptedCaseNames)
    }

    /// One crafted `session_data`.
    private struct CraftedMessage: Sendable {
        /// What is special about it.
        let name: String
        /// The `ephemeral` member.
        let ephemeral: String
        /// The `ciphertext` member.
        let ciphertext: String
        /// The `mac` member.
        let mac: String
    }

    /// What vodozemac's side observed.
    private struct Observation: Sendable {
        /// Fabric's decryption of vodozemac's ciphertexts.
        let fabricDecrypted: [Decision]
        /// vodozemac's decryption of Fabric's ciphertexts.
        let vodozemacDecrypted: [Decision]
        /// Whether Fabric derives vodozemac's public key from vodozemac's private key.
        let derivedPublicKeyMatches: Bool
        /// vodozemac's decisions on the crafted messages.
        let craftedDecisions: [Decision]
    }

    /// The crafted cases in order.
    private static let caseNames = [
        "valid", "mac one byte", "mac seven bytes", "mac full tag", "mac empty", "mac 33 bytes", "mac altered",
        "pad zero", "pad seventeen", "pad inconsistent", "pad full block", "pad two", "ciphertext 15 bytes", "ciphertext empty",
        "ciphertext last byte altered", "ephemeral zero", "ephemeral u=1", "ephemeral 31 bytes", "padded base64", "url-safe base64",
    ]

    /// The crafted cases both sides accept.
    private static let acceptedCaseNames = ["valid", "mac one byte", "mac seven bytes", "mac full tag", "pad full block", "pad two", "padded base64"]

    /// Runs both directions and the crafted cases against vodozemac.
    private static func observe(
        _ oracle: EIPeer, fabricKey: BackupPrivateKey, sharedKey: BackupPrivateKey, plaintexts: [[UInt8]], crafted: [CraftedMessage]
    ) async throws -> Observation {
        let toFabric = try await oracle.many(
            "pk_encrypt", plaintexts.map { ["public_key": .string(fabricKey.publicKey.base64), "plaintext": .string(Base64.encode($0))] })
        let fabricDecrypted = toFabric.map { message in
            Decision.of {
                try BackupCipher.decrypt(
                    try BackupCiphertext(
                        ephemeralBase64: try message.member("ephemeral").string(), ciphertextBase64: try message.member("ciphertext").string(),
                        macBase64: try message.member("mac").string()),
                    with: fabricKey
                ).revealed
            }
        }
        let decryption = try await oracle.send("pk_decryption_new", ["secret": .string(Base64.encode(sharedKey.key.secret.revealed))])
        let handle: JSONValue = .number(JSONNumber(try decryption.member("decryption").int64()))
        let fromFabric = try plaintexts.map { try BackupCipher.encrypt(SecretBytes($0), for: sharedKey.publicKey) }
        let vodozemacDecrypted = try await oracle.many(
            "pk_decrypt",
            fromFabric.map {
                ["decryption": handle, "ciphertext": .string($0.ciphertextBase64), "mac": .string($0.macBase64), "ephemeral": .string($0.ephemeralBase64)]
            }
        ).map { try OracleVerdict($0).decision }
        let generated = try await oracle.send("pk_decryption_new", [:])
        let derived = try BackupPrivateKey(secret: SecretBytes(try Base64.decode(try generated.member("secret").string())))
        let craftedDecisions = try await oracle.many(
            "pk_decrypt",
            crafted.map { ["decryption": handle, "ciphertext": .string($0.ciphertext), "mac": .string($0.mac), "ephemeral": .string($0.ephemeral)] }
        ).map { try OracleVerdict($0).decision }
        return Observation(
            fabricDecrypted: fabricDecrypted, vodozemacDecrypted: vodozemacDecrypted,
            derivedPublicKeyMatches: derived.publicKey.base64 == (try generated.member("public_key").string()), craftedDecisions: craftedDecisions)
    }

    /// The crafted messages, built from the spec's construction with the test's own ephemeral key so the
    /// final block and the MAC can be chosen freely.
    private static func craftedCases(
        recipient: Curve25519PublicKey, ephemeral: Curve25519PrivateKey, generator: inout SplitMix64
    ) throws -> [CraftedMessage] {
        let shared = try KeyAgreement.agree(ephemeral, recipient)
        let derived = HKDF.sha256(input: shared, salt: .zero, info: [], length: .cipherKeys).revealed
        let aes = try AES256Key(SecretBytes(Array(derived.prefix(32))))
        let macKey = SecretBytes(Array(derived.dropFirst(32).prefix(32)))
        let iv = try AESBlock(Array(derived.dropFirst(64)))
        let tag = HMACSHA256.tag(key: macKey, message: [])
        let blocks: (_ finalBlock: [UInt8]) throws -> [UInt8] = { finalBlock in
            Array(try AESCBC.encrypt(key: aes, iv: iv, plaintext: Array(#"{"session_key":"x"}"#.utf8).prefix(16) + finalBlock).dropLast(16))
        }
        let valid = try AESCBC.encrypt(key: aes, iv: iv, plaintext: Array(#"{"session_key":"valid"}"#.utf8))
        let ephemeralText = ephemeral.publicKey.base64
        let message: (String, [UInt8], [UInt8], String) -> CraftedMessage = { name, ciphertext, mac, key in
            CraftedMessage(name: name, ephemeral: key, ciphertext: Base64.encode(ciphertext), mac: Base64.encode(mac))
        }
        let lowOrder = [UInt8(1)] + Array(repeating: 0, count: 31)
        let filler = RandomBytes.bytes(count: 13, using: &generator)
        return [
            message("valid", valid, Array(tag.prefix(8)), ephemeralText),
            message("mac one byte", valid, Array(tag.prefix(1)), ephemeralText),
            message("mac seven bytes", valid, Array(tag.prefix(7)), ephemeralText),
            message("mac full tag", valid, tag, ephemeralText),
            message("mac empty", valid, [], ephemeralText),
            message("mac 33 bytes", valid, tag + [0], ephemeralText),
            message("mac altered", valid, [tag[0] ^ 0x01] + tag.dropFirst().prefix(7), ephemeralText),
            message("pad zero", try blocks(filler + [0x01, 0x01, 0x00]), Array(tag.prefix(8)), ephemeralText),
            message("pad seventeen", try blocks(filler + [0x11, 0x11, 0x11]), Array(tag.prefix(8)), ephemeralText),
            message("pad inconsistent", try blocks(filler + [0x03, 0x02, 0x03]), Array(tag.prefix(8)), ephemeralText),
            message("pad full block", try blocks(Array(repeating: 0x10, count: 16)), Array(tag.prefix(8)), ephemeralText),
            message("pad two", try blocks(filler + [0x41, 0x02, 0x02]), Array(tag.prefix(8)), ephemeralText),
            message("ciphertext 15 bytes", Array(valid.prefix(15)), Array(tag.prefix(8)), ephemeralText),
            message("ciphertext empty", [], Array(tag.prefix(8)), ephemeralText),
            message("ciphertext last byte altered", valid.dropLast() + [(valid.last ?? 0) ^ 0x5A], Array(tag.prefix(8)), ephemeralText),
            message("ephemeral zero", valid, Array(tag.prefix(8)), Base64.encode(Array(repeating: 0, count: 32))),
            message("ephemeral u=1", valid, Array(tag.prefix(8)), Base64.encode(lowOrder)),
            message("ephemeral 31 bytes", valid, Array(tag.prefix(8)), Base64.encode(Array(ephemeral.publicKey.bytes.prefix(31)))),
            CraftedMessage(
                name: "padded base64", ephemeral: ephemeralText + "=", ciphertext: Base64.encode(valid) + Self.padding(valid.count),
                mac: Base64.encode(Array(tag.prefix(8))) + "="),
            CraftedMessage(
                name: "url-safe base64", ephemeral: ephemeralText,
                ciphertext: String(Base64.encode(valid).map { $0 == "+" ? "-" : $0 == "/" ? "_" : $0 }) + (Base64.encode(valid).contains(where: { $0 == "+" || $0 == "/" }) ? "" : "-"),
                mac: Base64.encode(Array(tag.prefix(8)))),
        ]
    }

    /// The `=` padding standard Base64 adds for `count` bytes.
    private static func padding(_ count: Int) -> String {
        String(repeating: "=", count: (3 - count % 3) % 3)
    }
}
