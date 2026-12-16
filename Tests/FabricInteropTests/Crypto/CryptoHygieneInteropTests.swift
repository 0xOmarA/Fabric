import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestTime
import Testing

/// Low-order and zero keys against vodozemac 0.10 (C65, EI 4.1 level L2): every such key is refused by
/// both implementations wherever a key enters the protocol.
@Suite(.serialized) struct CryptoHygieneInteropTests {
    /// The Curve25519 low-order encodings: u = 0, 1, p − 1, p, p + 1 and the two order-8 points, with and
    /// without the top bit.
    static let curveLowOrder: [[UInt8]] = withTopBit([
        [0] + Array(repeating: 0, count: 31), [1] + Array(repeating: 0, count: 31),
        [0xEC] + Array(repeating: 0xFF, count: 30) + [0x7F], [0xED] + Array(repeating: 0xFF, count: 30) + [0x7F],
        [0xEE] + Array(repeating: 0xFF, count: 30) + [0x7F],
        Hex.bytes("e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800"),
        Hex.bytes("5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157"),
    ])

    /// The Ed25519 small-order encodings: y = 0, 1, p − 1, p, p + 1 and the two order-8 values, with and
    /// without the sign bit.
    static let edwardsSmallOrder: [[UInt8]] = withTopBit([
        [0] + Array(repeating: 0, count: 31), [1] + Array(repeating: 0, count: 31),
        [0xEC] + Array(repeating: 0xFF, count: 30) + [0x7F], [0xED] + Array(repeating: 0xFF, count: 30) + [0x7F],
        [0xEE] + Array(repeating: 0xFF, count: 30) + [0x7F],
        Hex.bytes("26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05"),
        Hex.bytes("c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a"),
    ])

    /// Each encoding followed by the same encoding with bit 255 set.
    private static func withTopBit(_ encodings: [[UInt8]]) -> [[UInt8]] {
        encodings + encodings.map { Array($0.dropLast()) + [($0.last ?? 0) | 0x80] }
    }

    /// Low-order and zero Curve25519 keys never yield a session in either implementation: as a peer's
    /// identity or one-time key for an outbound session, as the base or identity key of a pre-key message,
    /// or as the ratchet key of a normal message, while the unmodified inputs are accepted by both.
    /// Small-order and zero Ed25519 keys parse in both and never verify a signature, including the
    /// universal forgery that CryptoKit alone accepts.
    @Test func lowOrderAndZeroKeysRejectedLikeVodozemac() async throws {
        // Arrange
        var generator = SplitMix64(seed: 0xC65)
        let fabricAccount = try OlmAccountSecrets.generate(using: &generator)
        let honest = try Ed25519PrivateKey.generate(using: &generator)
        let honestSignature = try honest.sign(Array("message".utf8)).bytes

        // Act
        let cases = try await Vodozemac.with { vodozemac in
            var local = generator
            let fixture = try await LowOrderFixture.make(fabricAccount, vodozemac, using: &local)
            let curve = try await Self.curveCases(fixture, vodozemac)
            let edwards = try await Self.edwardsCases(vodozemac, honestKey: honest.publicKey, honestSignature: honestSignature)
            return curve + edwards
        }

        // Assert
        let baselines = cases.filter { $0.label.hasPrefix("unmodified") }
        let parses = cases.filter { $0.label.hasPrefix("parse") }
        let lowOrder = cases.filter { !$0.label.hasPrefix("unmodified") && !$0.label.hasPrefix("parse") }
        #expect(baselines.count == 4)
        #expect(baselines.filter { $0.fabric == .refused || $0.vodozemac == .refused }.map(\.label) == [])
        #expect(lowOrder.count == 14 * 5 + 14 * 2)
        #expect(lowOrder.filter { $0.fabric != .refused || $0.vodozemac != .refused }.map(\.label) == [])
        #expect(parses.count == 14)
        #expect(parses.filter { $0.fabric != .accepted([]) || $0.vodozemac != .accepted([]) }.map(\.label) == [])
    }

    /// A Fabric session with a vodozemac peer, and one pre-key and one normal message Fabric produced.
    private struct LowOrderFixture {
        /// Fabric's device keys.
        let account: OlmAccountSecrets
        /// The vodozemac peer account.
        let peer: OracleAccount
        /// The peer's session with Fabric.
        let peerSession: Int64
        /// A pre-key message from Fabric for a second, fresh one-time key of the peer.
        let preKey: [UInt8]
        /// A normal message from Fabric on the established session.
        let normal: [UInt8]

        /// Establishes the session and produces the two messages.
        static func make(_ account: OlmAccountSecrets, _ vodozemac: Vodozemac, using generator: inout SplitMix64)
            async throws -> LowOrderFixture
        {
            let peer = try await vodozemac.newAccount(oneTimeKeys: 2)
            let session = try Olm.createOutbound(
                account, peerIdentity: peer.identityKey, peerOneTimeKey: peer.oneTimeKeys[0], using: &generator)
            let first = try Olm.encrypt(session, Array("x".utf8), using: &generator)
            let peerSession = try await vodozemac.inbound(
                to: peer, from: account.identityKey.publicKey, body: first.message.bytes, isolation: .inPlace
            ).handle()
            let reply = try await vodozemac.encrypt(peerSession, Array("y".utf8))
            let established = try Olm.decrypt(first.successor, reply).successor
            let second = try Olm.createOutbound(
                account, peerIdentity: peer.identityKey, peerOneTimeKey: peer.oneTimeKeys[1], using: &generator)
            return LowOrderFixture(
                account: account, peer: peer, peerSession: peerSession,
                preKey: try Olm.encrypt(second, Array("p".utf8), using: &generator).message.bytes,
                normal: try Olm.encrypt(established, Array("z".utf8), using: &generator).message.bytes)
        }
    }

    /// The Curve25519 cases: outbound with a low-order identity or one-time key, and pre-key and normal
    /// messages whose keys were overwritten with low-order encodings.
    private static func curveCases(_ fixture: LowOrderFixture, _ vodozemac: Vodozemac) async throws -> [AgreementCase] {
        let fabricIdentity = fixture.account.identityKey.publicKey.base64
        let peerOneTimeKey = fixture.peer.oneTimeKeys[1].base64
        let baselineOutbound = try await outbound(vodozemac, fixture.peer, identity: fabricIdentity, oneTimeKey: peerOneTimeKey)
        let baselinePreKey = try await inbound(vodozemac, fixture.peer, identity: fabricIdentity, body: fixture.preKey)
        let baselineNormal = try await vodozemac.decrypt(fixture.peerSession, type: .normal, body: fixture.normal, isolation: .copy)
        var cases = [
            AgreementCase(label: "unmodified outbound", fabric: .accepted([]), vodozemac: baselineOutbound.decision.withoutPayload),
            AgreementCase(
                label: "unmodified pre-key", fabric: Decision.of { try OlmPreKeyMessage(decoding: fixture.preKey).bytes }.withoutPayload,
                vodozemac: baselinePreKey.decision.withoutPayload),
            AgreementCase(
                label: "unmodified normal", fabric: Decision.of { try OlmMessage(decoding: fixture.normal).bytes }.withoutPayload,
                vodozemac: baselineNormal.decision.withoutPayload),
        ]
        for (number, low) in curveLowOrder.enumerated() {
            let lowText = Base64.encode(low)
            let fabricKey = Decision.of { try Curve25519PublicKey(validating: low).bytes }.withoutPayload
            let asIdentity = try await outbound(vodozemac, fixture.peer, identity: lowText, oneTimeKey: peerOneTimeKey)
            let asOneTimeKey = try await outbound(vodozemac, fixture.peer, identity: fabricIdentity, oneTimeKey: lowText)
            let lowBase = replacing(fixture.preKey, 37..<69, with: low)
            let lowIdentity = replacing(fixture.preKey, 71..<103, with: low)
            let lowRatchet = replacing(fixture.normal, 3..<35, with: low)
            let baseVerdict = try await inbound(vodozemac, fixture.peer, identity: fabricIdentity, body: lowBase)
            let identityVerdict = try await inbound(vodozemac, fixture.peer, identity: lowText, body: lowIdentity)
            let ratchetVerdict = try await vodozemac.decrypt(fixture.peerSession, type: .normal, body: lowRatchet, isolation: .copy)
            cases += [
                AgreementCase(label: "outbound to low identity \(number)", fabric: fabricKey, vodozemac: asIdentity.decision.withoutPayload),
                AgreementCase(label: "outbound to low one-time key \(number)", fabric: fabricKey, vodozemac: asOneTimeKey.decision.withoutPayload),
                AgreementCase(
                    label: "pre-key with low base key \(number)", fabric: Decision.of { try OlmPreKeyMessage(decoding: lowBase).bytes },
                    vodozemac: baseVerdict.decision),
                AgreementCase(
                    label: "pre-key with low identity key \(number)",
                    fabric: Decision.of { try OlmPreKeyMessage(decoding: lowIdentity).bytes }, vodozemac: identityVerdict.decision),
                AgreementCase(
                    label: "normal message with low ratchet key \(number)",
                    fabric: Decision.of { try OlmMessage(decoding: lowRatchet).bytes }, vodozemac: ratchetVerdict.decision),
            ]
        }
        return cases
    }

    /// The Ed25519 cases: parsing each small-order key, and verifying the universal forgery and an honest
    /// signature under it.
    private static func edwardsCases(_ vodozemac: Vodozemac, honestKey: Ed25519PublicKey, honestSignature: [UInt8])
        async throws -> [AgreementCase]
    {
        let forgery = [UInt8(1)] + Array(repeating: 0, count: 63)
        let message = Array("message".utf8)
        let baseline = try await verify(vodozemac, key: honestKey.bytes, signature: honestSignature, message: message)
        var cases = [
            AgreementCase(
                label: "unmodified signature", fabric: fabricVerdict(honestKey.bytes, honestSignature, message),
                vodozemac: baseline.decision.withoutPayload)
        ]
        for (number, small) in edwardsSmallOrder.enumerated() {
            let parse = try OracleVerdict(try await vodozemac.send("ed25519_parse", ["key": .string(Base64.encode(small))]))
            let forged = try await verify(vodozemac, key: small, signature: forgery, message: message)
            let honest = try await verify(vodozemac, key: small, signature: honestSignature, message: message)
            cases += [
                AgreementCase(
                    label: "parse small-order key \(number)", fabric: Decision.of { try Ed25519PublicKey(validating: small).bytes }.withoutPayload,
                    vodozemac: parse.decision.withoutPayload),
                AgreementCase(
                    label: "forgery under small-order key \(number)", fabric: fabricVerdict(small, forgery, message),
                    vodozemac: forged.decision.withoutPayload),
                AgreementCase(
                    label: "honest signature under small-order key \(number)", fabric: fabricVerdict(small, honestSignature, message),
                    vodozemac: honest.decision.withoutPayload),
            ]
        }
        return cases
    }

    /// Fabric's verification verdict as a decision; a key or signature that does not parse is refused.
    static func fabricVerdict(_ key: [UInt8], _ signature: [UInt8], _ message: [UInt8]) -> Decision {
        let check = try? Ed25519PublicKey(validating: key).verifies(Ed25519Signature(validating: signature), over: message)
        return check == .valid ? .accepted([]) : .refused
    }

    /// vodozemac's verification of raw key and signature bytes.
    static func verify(_ vodozemac: Vodozemac, key: [UInt8], signature: [UInt8], message: [UInt8]) async throws -> OracleVerdict {
        try OracleVerdict(
            try await vodozemac.send(
                "ed25519_verify",
                [
                    "key": .string(Base64.encode(key)), "signature": .string(Base64.encode(signature)),
                    "message": .string(Base64.encode(message)),
                ]))
    }

    /// vodozemac's outbound attempt with raw Base64 keys (low-order keys parse in vodozemac).
    private static func outbound(_ vodozemac: Vodozemac, _ account: OracleAccount, identity: String, oneTimeKey: String)
        async throws -> OracleVerdict
    {
        try OracleVerdict(
            try await vodozemac.send(
                "session_outbound",
                ["account": .number(JSONNumber(account.handle)), "identity_key": .string(identity), "one_time_key": .string(oneTimeKey)]))
    }

    /// vodozemac's inbound attempt on a copy of `account` with a raw Base64 sender key.
    private static func inbound(_ vodozemac: Vodozemac, _ account: OracleAccount, identity: String, body: [UInt8])
        async throws -> OracleVerdict
    {
        try OracleVerdict(
            try await vodozemac.send(
                "session_inbound",
                [
                    "account": .number(JSONNumber(account.handle)), "identity_key": .string(identity),
                    "body": .string(Base64.encode(body)), "isolated": .bool(true),
                ]))
    }

    /// `bytes` with `replacement` written over positions `range`.
    private static func replacing(_ bytes: [UInt8], _ range: Range<Int>, with replacement: [UInt8]) -> [UInt8] {
        Array(bytes[..<range.lowerBound]) + replacement + Array(bytes[range.upperBound...])
    }
}
