import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestTime
import Foundation
import Testing

/// Malformed inputs against vodozemac 0.10 (C65, EI 4.1 level L2): every variant of a real Olm message,
/// pre-key message, Megolm message, session key, export, public key and signature is decided by Fabric and
/// by vodozemac from the same state, and the decisions (with the plaintext when accepted) must agree.
@Suite(.serialized) struct MalformedInputInteropTests {
    /// Fabric and vodozemac accept and refuse exactly the same malformed inputs: truncations, bit flips,
    /// extensions, other version bytes and structurally rewritten payloads (reordered, repeated, unknown,
    /// missing and oddly encoded fields) of Olm normal and pre-key messages, Megolm messages, session keys
    /// and exports; other Base64 spellings of keys; random Ed25519 encodings; and altered signatures.
    /// Every family contains inputs both implementations accept, so agreement is never vacuous.
    @Test func malformedInputsAcceptRejectAgreeWithVodozemac() async throws {
        // Arrange
        var generator = SplitMix64(seed: 0xBAD_C65)
        let account = try OlmAccountSecrets.generate(using: &generator)
        let oneTimeKeys = try (0..<2).map { _ in try Curve25519PrivateKey.generate(using: &generator) }
        let randomKeys = (0..<300).map { _ in RandomBytes.bytes(count: 32, using: &generator) }
        let signer = try Ed25519PrivateKey.generate(using: &generator)

        // Act
        let families = try await Vodozemac.with { vodozemac in
            var local = generator
            return [
                "olm normal": try await Self.olmNormalCases(account, oneTimeKeys[0], vodozemac, using: &local),
                "olm pre-key": try await Self.olmPreKeyCases(account, oneTimeKeys[1], vodozemac),
                "megolm": try await Self.megolmCases(vodozemac),
                "keys": try await Self.keyCases(randomKeys, vodozemac),
                "signatures": try await Self.signatureCases(signer, vodozemac),
            ]
        }

        // Assert
        let all = families.values.flatMap { $0 }
        #expect(all.count > 2_500)
        #expect(all.filter { !$0.agrees }.map(\.mismatch) == [])
        #expect(families.filter { _, cases in !cases.contains { $0.fabric != .refused } }.map(\.key) == [])
        #expect(families.filter { _, cases in !cases.contains { $0.fabric == .refused } }.map(\.key) == [])
    }

    /// Olm normal-message variants decided by Fabric's session and by a vodozemac twin of it.
    private static func olmNormalCases(
        _ account: OlmAccountSecrets, _ oneTimeKey: Curve25519PrivateKey, _ vodozemac: Vodozemac,
        using generator: inout SplitMix64
    ) async throws -> [AgreementCase] {
        let sender = try await vodozemac.newAccount(oneTimeKeys: 0)
        let peer = try await vodozemac.outbound(
            from: sender, identity: account.identityKey.publicKey, oneTimeKey: oneTimeKey.publicKey
        ).handle()
        let first = try await vodozemac.encrypt(peer, Array("first".utf8))
        let inbound = try Olm.createInbound(
            account, peerIdentity: sender.identityKey, message: try OlmPreKeyMessage(decoding: first.bytes), oneTimeKey: oneTimeKey)
        let reply = try Olm.encrypt(inbound.session, Array("reply".utf8), using: &generator)
        _ = try await vodozemac.decrypt(peer, type: reply.message.type, body: reply.message.bytes, isolation: .inPlace)
        _ = try await vodozemac.encrypt(peer, Array("skipped".utf8))
        let message = try await vodozemac.encrypt(peer, Array("normal".utf8))
        let state = reply.successor
        let twin = try await vodozemac.twinSession(of: state)
        let variants =
            [MalformedVariant(label: "unmodified", bytes: message.bytes)]
            + MalformedVariants.generic(message.bytes, versions: [0, 2, 4])
        let typed = variants.map { (variant: $0, type: OlmMessageType.normal) }
            + [(variant: MalformedVariant(label: "normal bytes as a pre-key message", bytes: message.bytes), type: OlmMessageType.preKey)]
        let verdicts = try await vodozemac.many(
            "session_decrypt", typed.map { Vodozemac.decryptArguments(twin, $0.type, $0.variant.bytes, .copy) })
        return try zip(typed, verdicts).map { entry, verdict in
            let fabric = Decision.of {
                let ciphertext: OlmCiphertext =
                    switch entry.type {
                    case .normal: .normal(try OlmMessage(decoding: entry.variant.bytes))
                    case .preKey: .preKey(try OlmPreKeyMessage(decoding: entry.variant.bytes))
                    }
                return try Olm.decrypt(state, ciphertext).plaintext.revealed
            }
            return AgreementCase(label: "normal \(entry.variant.label)", fabric: fabric, vodozemac: try OracleVerdict(verdict).decision)
        }
    }

    /// Olm pre-key variants decided by Fabric's account and by a vodozemac twin of it creating a session.
    private static func olmPreKeyCases(_ account: OlmAccountSecrets, _ oneTimeKey: Curve25519PrivateKey, _ vodozemac: Vodozemac)
        async throws -> [AgreementCase]
    {
        let sender = try await vodozemac.newAccount(oneTimeKeys: 0)
        let peer = try await vodozemac.outbound(
            from: sender, identity: account.identityKey.publicKey, oneTimeKey: oneTimeKey.publicKey
        ).handle()
        let message = try await vodozemac.encrypt(peer, Array("pre-key".utf8))
        guard case .preKey(let preKey) = message else {
            throw OracleError.refused("vodozemac's first message was not a pre-key message")
        }
        let fields = [
            MalformedVariants.Field(number: 1, value: preKey.oneTimeKey.bytes),
            MalformedVariants.Field(number: 2, value: preKey.baseKey.bytes),
            MalformedVariants.Field(number: 3, value: preKey.identityKey.bytes),
            MalformedVariants.Field(number: 4, value: preKey.message.bytes),
        ]
        let variants =
            [MalformedVariant(label: "unmodified", bytes: preKey.bytes)]
            + MalformedVariants.generic(preKey.bytes, versions: [0, 2, 4])
            + MalformedVariants.structured(version: 3, fields: fields)
        let twin = try await vodozemac.twinAccount(of: account, oneTimeKeys: [oneTimeKey])
        let verdicts = try await vodozemac.many(
            "session_inbound", variants.map { Vodozemac.inboundArguments(twin, sender.identityKey, $0.bytes, .copy) })
        return try zip(variants, verdicts).map { variant, verdict in
            let fabric = Decision.of {
                try Olm.createInbound(
                    account, peerIdentity: sender.identityKey, message: try OlmPreKeyMessage(decoding: variant.bytes),
                    oneTimeKey: oneTimeKey
                ).plaintext.revealed
            }
            return AgreementCase(label: "pre-key \(variant.label)", fabric: fabric, vodozemac: try OracleVerdict(verdict).decision)
        }
    }

    /// Megolm message, session key and export variants decided by Fabric and by vodozemac.
    private static func megolmCases(_ vodozemac: Vodozemac) async throws -> [AgreementCase] {
        let group = try await vodozemac.send("group_new", [:])
        let groupHandle = try group.member("group").int64()
        let sessionKeyText = try group.member("session_key").string()
        let messages = try await vodozemac.many(
            "group_encrypt",
            (0..<4).map { ["group": .number(JSONNumber(groupHandle)), "plaintext": .string(Base64.encode(Array("megolm \($0)".utf8)))] }
        ).map { try Base64.decode(try $0.member("body").string()) }
        let inbound = try Megolm.inbound(from: try MegolmSessionKey(base64: sessionKeyText))
        let theirInbound = try OracleVerdict(try await vodozemac.send("inbound_group_new", ["session_key": .string(sessionKeyText)])).handle()
        let cache = MegolmRatchetCache()
        let messageVariants =
            [MalformedVariant(label: "unmodified", bytes: messages[3])] + MalformedVariants.generic(messages[3], versions: [0, 2, 4])
        let messageVerdicts = try await vodozemac.many(
            "inbound_group_decrypt",
            messageVariants.map { ["inbound": .number(JSONNumber(theirInbound)), "body": .string(Base64.encode($0.bytes))] })
        let messageCases = try zip(messageVariants, messageVerdicts).map { variant, verdict in
            AgreementCase(
                label: "megolm message \(variant.label)",
                fabric: Decision.of { try Megolm.decryptNow(inbound, try MegolmMessage(decoding: variant.bytes), cache: cache).plaintext.revealed },
                vodozemac: try OracleVerdict(verdict).decision)
        }
        let keyBytes = try Base64.decode(sessionKeyText)
        let keyInputs =
            ([MalformedVariant(label: "unmodified", bytes: keyBytes)] + MalformedVariants.generic(keyBytes, versions: [0, 1, 3]))
            .map { SpelledInput(label: "session key \($0.label)", text: Base64.encode($0.bytes)) }
            + spellings(of: keyBytes).map { SpelledInput(label: "session key \($0.label)", text: $0.text) }
        let keyVerdicts = try await vodozemac.many("inbound_group_new", keyInputs.map { ["session_key": .string($0.text)] })
        let keyCases = try zip(keyInputs, keyVerdicts).map { input, verdict in
            AgreementCase(
                label: input.label,
                fabric: Decision.of { try Megolm.inbound(from: try MegolmSessionKey(base64: input.text)).firstKnownIndex.value.bytes },
                vodozemac: try Self.firstKnownIndex(verdict))
        }
        let export = try Megolm.export(inbound, at: MessageIndex(2)).bytes.revealed
        let exportInputs =
            ([MalformedVariant(label: "unmodified", bytes: export)] + MalformedVariants.generic(export, versions: [0, 2]))
            .map { SpelledInput(label: "export \($0.label)", text: Base64.encode($0.bytes)) }
            + spellings(of: export).map { SpelledInput(label: "export \($0.label)", text: $0.text) }
        let exportVerdicts = try await vodozemac.many("inbound_group_import", exportInputs.map { ["exported": .string($0.text)] })
        let exportCases = try zip(exportInputs, exportVerdicts).map { input, verdict in
            AgreementCase(
                label: input.label,
                fabric: Decision.of { try Megolm.inbound(importing: try MegolmExportedKey(base64: input.text)).firstKnownIndex.value.bytes },
                vodozemac: try Self.firstKnownIndex(verdict))
        }
        return messageCases + keyCases + exportCases
    }

    /// Ed25519 parsing of random encodings and Curve25519 parsing of other Base64 spellings of a real key.
    private static func keyCases(_ randomKeys: [[UInt8]], _ vodozemac: Vodozemac) async throws -> [AgreementCase] {
        let edwardsVerdicts = try await vodozemac.many("ed25519_parse", randomKeys.map { ["key": .string(Base64.encode($0))] })
        let edwards = try zip(randomKeys, edwardsVerdicts).enumerated().map { number, entry in
            AgreementCase(
                label: "random Ed25519 encoding \(number)",
                fabric: Decision.of { try Ed25519PublicKey(validating: entry.0).bytes }.withoutPayload,
                vodozemac: try OracleVerdict(entry.1).decision.withoutPayload)
        }
        let real = Base64.encode(randomKeys[0])
        let spellings = [
            real, real + "=", real + "==", String(real.dropLast()), real + "A", String(real.dropLast()) + "B", " " + real,
            real.replacingOccurrences(of: "+", with: "-"), String(real.dropLast(2)), real + "AAAA",
        ]
        let curveVerdicts = try await vodozemac.many("curve25519_parse", spellings.map { ["key": .string($0)] })
        let curve = try zip(spellings, curveVerdicts).map { text, verdict in
            AgreementCase(
                label: "Curve25519 spelling \(text)", fabric: Decision.of { try Curve25519PublicKey(base64: text).bytes }.withoutPayload,
                vodozemac: try OracleVerdict(verdict).decision.withoutPayload)
        }
        return edwards + curve
    }

    /// Verification of an honest signature, its bit flips, a non-canonical S and other lengths.
    private static func signatureCases(_ signer: Ed25519PrivateKey, _ vodozemac: Vodozemac) async throws -> [AgreementCase] {
        let message = Array("signed bytes".utf8)
        let signature = try signer.sign(message).bytes
        let order = Hex.bytes("edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010")
        let nonCanonical = Array(signature.prefix(32)) + addLittleEndian(Array(signature.suffix(32)), order)
        let variants =
            [MalformedVariant(label: "unmodified", bytes: signature), MalformedVariant(label: "S + L", bytes: nonCanonical)]
            + MalformedVariants.generic(signature, versions: [])
        let verdicts = try await vodozemac.many(
            "ed25519_verify",
            variants.map {
                [
                    "key": .string(signer.publicKey.base64), "signature": .string(Base64.encode($0.bytes)),
                    "message": .string(Base64.encode(message)),
                ]
            })
        return try zip(variants, verdicts).map { variant, verdict in
            AgreementCase(
                label: "signature \(variant.label)",
                fabric: CryptoHygieneInteropTests.fabricVerdict(signer.publicKey.bytes, variant.bytes, message),
                vodozemac: try OracleVerdict(verdict).decision.withoutPayload)
        }
    }

    /// A Base64 input and what was done to it.
    private struct SpelledInput {
        /// What the input is.
        let label: String
        /// The text given to both implementations.
        let text: String
    }

    /// Other Base64 spellings of `bytes`: padded, partly padded, URL-safe, with a space, with non-zero
    /// trailing bits.
    private static func spellings(of bytes: [UInt8]) -> [SpelledInput] {
        let plain = Base64.encode(bytes)
        let padding = String(repeating: "=", count: (4 - plain.count % 4) % 4)
        return [
            SpelledInput(label: "spelled padded", text: plain + padding),
            SpelledInput(label: "spelled with one pad too many", text: plain + padding + "="),
            SpelledInput(label: "spelled url-safe", text: plain.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")),
            SpelledInput(label: "spelled with a space", text: String(plain.prefix(20)) + " " + String(plain.dropFirst(20))),
            SpelledInput(label: "spelled with non-zero trailing bits", text: String(plain.dropLast()) + "B"),
        ]
    }

    /// vodozemac's inbound-session result as a decision whose payload is the big-endian first index.
    private static func firstKnownIndex(_ verdict: JSONView) throws -> Decision {
        guard try verdict.member("accepted").bool() else {
            return .refused
        }
        return .accepted(UInt32(try verdict.member("first_known_index").int64()).bytes)
    }

    /// The little-endian sum of two 32-byte numbers, modulo 2^256.
    private static func addLittleEndian(_ lhs: [UInt8], _ rhs: [UInt8]) -> [UInt8] {
        zip(lhs, rhs).reduce(into: (digits: [UInt8](), carry: 0)) { state, pair in
            let total = Int(pair.0) + Int(pair.1) + state.carry
            state.digits.append(UInt8(total & 0xFF))
            state.carry = total >> 8
        }.digits
    }
}

extension UInt32 {
    /// The big-endian bytes.
    var bytes: [UInt8] { (0..<4).reversed().map { UInt8(truncatingIfNeeded: self >> ($0 * 8)) } }
}
