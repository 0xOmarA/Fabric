import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestTime
import Testing

/// The Olm limits of EI V1, V2 and V8 against vodozemac 0.10 (EI 4.1 level L2): vodozemac sends, Fabric
/// receives, and every delivery is also decided by a vodozemac twin of Fabric's state.
@Suite(.serialized) struct OlmLimitsInteropTests {
    /// Forty skipped keys per chain (V1), a chain gap of 2,000 (V2) and five receiving chains (V8) hold in
    /// Fabric exactly as in vodozemac: with 39, 40, 41 and 50 skipped messages Fabric recovers 39, 40, 40
    /// and 40 of them; a message 2,000 ahead decrypts and one 2,001 ahead does not; a message held through
    /// 3, 4 or 5 ratchet turns decrypts and through 6 or 8 does not; and a vodozemac twin of Fabric's state
    /// decides every one of these deliveries the same way, with the same successor state.
    @Test func olmLimitsMatchVodozemac() async throws {
        // Arrange
        var generator = SplitMix64(seed: 0x1_1A17)
        let account = try OlmAccountSecrets.generate(using: &generator)
        let oneTimeKeys = try (0..<10).map { _ in try Curve25519PrivateKey.generate(using: &generator) }

        // Act
        let outcome = try await Vodozemac.with { vodozemac in
            let twin = OlmTwin(vodozemac: vodozemac)
            var local = generator
            var keys = oneTimeKeys.makeIterator()
            var recovered: [Int] = []
            for skip in [39, 40, 41, 50] {
                var link = try await Link.establish(account, keys.next(), twin, using: &local)
                let sent = try await link.peerSends(skip + 1, vodozemac)
                let newest = try await twin.decrypt(link.fabric, sent[skip], label: "skip \(skip): newest")
                link.fabric = newest.successor ?? link.fabric
                var count = 0
                for (number, message) in sent.prefix(skip).enumerated() {
                    let step = try await twin.decrypt(link.fabric, message, label: "skip \(skip): message \(number)")
                    link.fabric = step.successor ?? link.fabric
                    count += step.decision == .refused ? 0 : 1
                }
                recovered.append(count)
            }
            let gap = try await Link.establish(account, keys.next(), twin, using: &local)
            let far = try await gap.peerSends(2_002, vodozemac)
            let gapDecisions = [
                try await twin.decrypt(gap.fabric, far[2_000], label: "gap 2000").decision,
                try await twin.decrypt(gap.fabric, far[2_001], label: "gap 2001").decision,
            ]
            var held: [Decision] = []
            for turns in [3, 4, 5, 6, 8] {
                var link = try await Link.establish(account, keys.next(), twin, using: &local)
                let kept = try await link.peerSends(1, vodozemac)[0]
                for turn in 0..<turns {
                    try await link.roundTrip(label: "turns \(turns): round \(turn)", using: &local)
                }
                held.append(try await twin.decrypt(link.fabric, kept, label: "turns \(turns): held").decision)
            }
            return LimitsOutcome(recovered: recovered, gap: gapDecisions, held: held, disagreements: twin.disagreements)
        }

        // Assert
        #expect(outcome.disagreements == [])
        #expect(outcome.recovered == [39, 40, 40, 40])
        #expect(outcome.gap == [.accepted(Array("n2000".utf8)), .refused])
        #expect(outcome.held == [.accepted(Array("n0".utf8)), .accepted(Array("n0".utf8)), .accepted(Array("n0".utf8)), .refused, .refused])
    }

    /// What the limit scenarios produced.
    private struct LimitsOutcome: Sendable {
        /// Messages recovered after skipping 39, 40, 41 and 50.
        let recovered: [Int]
        /// Fabric's decisions on the messages 2,000 and 2,001 ahead.
        let gap: [Decision]
        /// Fabric's decisions on the held message after 3, 4, 5, 6 and 8 turns.
        let held: [Decision]
        /// Every twin disagreement.
        let disagreements: [String]
    }

    /// An established session from a vodozemac account to Fabric, both sides having decrypted a message.
    private struct Link {
        /// The twin checker (and through it the oracle).
        let twin: OlmTwin
        /// The vodozemac sender's session handle.
        let peer: Int64
        /// Fabric's session.
        var fabric: OlmSessionState

        /// vodozemac creates a session to Fabric's identity and `oneTimeKey`, Fabric accepts its first
        /// message and replies, and vodozemac decrypts the reply.
        static func establish(
            _ account: OlmAccountSecrets, _ oneTimeKey: Curve25519PrivateKey?, _ twin: OlmTwin,
            using generator: inout SplitMix64
        ) async throws -> Link {
            guard let oneTimeKey else {
                throw OracleError.refused("the scenario ran out of one-time keys")
            }
            let vodozemac = twin.vodozemac
            let sender = try await vodozemac.newAccount(oneTimeKeys: 0)
            let peer = try await vodozemac.outbound(
                from: sender, identity: account.identityKey.publicKey, oneTimeKey: oneTimeKey.publicKey
            ).handle()
            let first = try await vodozemac.encrypt(peer, Array("first".utf8))
            let session = try Olm.createInbound(
                account, peerIdentity: sender.identityKey, message: try OlmPreKeyMessage(decoding: first.bytes),
                oneTimeKey: oneTimeKey)
            let reply = try Olm.encrypt(session.session, Array("reply".utf8), using: &generator)
            _ = try await vodozemac.decrypt(peer, type: reply.message.type, body: reply.message.bytes, isolation: .inPlace)
            return Link(twin: twin, peer: peer, fabric: reply.successor)
        }

        /// vodozemac encrypts `count` numbered messages `n0`, `n1`, ... on its current chain.
        func peerSends(_ count: Int, _ vodozemac: Vodozemac) async throws -> [OlmCiphertext] {
            try await vodozemac.many(
                "session_encrypt",
                (0..<count).map { ["session": .number(JSONNumber(peer)), "plaintext": .string(Base64.encode(Array("n\($0)".utf8)))] }
            ).map { result in
                try OlmCiphertext(
                    type: try OlmMessageType(wire: Int(try result.member("type").int64())), base64: try result.member("body").string())
            }
        }

        /// One ratchet turn each way: vodozemac sends and Fabric decrypts (twin-checked), Fabric replies
        /// and vodozemac decrypts.
        mutating func roundTrip(label: String, using generator: inout SplitMix64) async throws {
            let vodozemac = twin.vodozemac
            let incoming = try await vodozemac.encrypt(peer, Array("a".utf8))
            fabric = try await twin.decrypt(fabric, incoming, label: "\(label) incoming").successor ?? fabric
            let reply = try Olm.encrypt(fabric, Array("b".utf8), using: &generator)
            fabric = reply.successor
            _ = try await vodozemac.decrypt(peer, type: reply.message.type, body: reply.message.bytes, isolation: .inPlace)
        }
    }
}
