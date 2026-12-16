import FabricCore
import FabricCrypto
import FabricTestTime
import Testing

/// Olm between Fabric and vodozemac 0.10 (EI 4.1 level L2, EI L2 of PLAN W1.3): real sessions in both
/// directions, and for every message Fabric handles, a vodozemac twin built from Fabric's exact state that
/// must reach the same decision, plaintext, bytes and successor state.
@Suite(.serialized) struct OlmInteropTests {
    /// The plaintext of message `number` of a stream named `stream`.
    private static func text(_ stream: String, _ number: Int) -> [UInt8] {
        Array("\(stream)\(number)".utf8)
    }

    /// The message with one byte flipped inside its ciphertext (twelve bytes before the end, which is
    /// ciphertext in both message types).
    private static func corrupted(_ message: OlmCiphertext) throws -> OlmCiphertext {
        let bytes = message.bytes.enumerated().map { $0.offset == message.bytes.count - 12 ? $0.element ^ 0x20 : $0.element }
        return switch message.type {
        case .preKey: .preKey(try OlmPreKeyMessage(decoding: bytes))
        case .normal: .normal(try OlmMessage(decoding: bytes))
        }
    }

    /// Fabric starts a session to vodozemac and vodozemac starts one to Fabric. Each side receives its
    /// peer's messages skipped, reordered, replayed and corrupted across several ratchet turns: vodozemac
    /// decrypts everything Fabric sends as expected, and Fabric's decision on everything it receives equals
    /// the decision of a vodozemac twin holding Fabric's state, with equal successor states.
    @Test func olmInteropBothDirectionsWithVodozemac() async throws {
        // Arrange
        var generator = SplitMix64(seed: 0x01_3A)
        let fabricAccount = try OlmAccountSecrets.generate(using: &generator)
        let fabricOneTimeKey = try Curve25519PrivateKey.generate(using: &generator)

        // Act
        let outcome = try await Vodozemac.with { vodozemac in
            let twin = OlmTwin(vodozemac: vodozemac)
            var local = generator
            let initiated = try await Self.fabricInitiates(account: fabricAccount, twin: twin, using: &local)
            let responded = try await Self.vodozemacInitiates(
                account: fabricAccount, oneTimeKey: fabricOneTimeKey, twin: twin, using: &local)
            return InteropOutcome(
                vodozemacReceived: initiated.peerDecisions, fabricReceivedAsInitiator: initiated.fabricDecisions,
                fabricReceivedAsResponder: responded.fabricDecisions, vodozemacReceivedFromResponder: responded.peerDecisions,
                disagreements: twin.disagreements)
        }

        // Assert
        #expect(outcome.disagreements == [])
        #expect(
            outcome.vodozemacReceived == [
                .accepted(Self.text("f", 2)), .accepted(Self.text("f", 0)), .accepted(Self.text("f", 4)),
                .accepted(Self.text("f", 1)), .refused, .refused, .accepted(Self.text("f", 3)),
                .accepted(Self.text("g", 0)), .accepted(Self.text("g", 1)), .accepted(Self.text("g", 2)),
            ])
        #expect(
            outcome.fabricReceivedAsInitiator == [
                .accepted(Self.text("v", 1)), .accepted(Self.text("v", 0)), .refused, .refused,
                .accepted(Self.text("v", 3)), .accepted(Self.text("v", 2)), .accepted(Self.text("w", 0)),
                .accepted(Self.text("w", 1)), .accepted(Self.text("w", 2)),
            ])
        #expect(
            outcome.fabricReceivedAsResponder == [
                .accepted(Self.text("q", 3)), .accepted(Self.text("q", 0)), .accepted(Self.text("q", 1)), .refused,
                .refused, .accepted(Self.text("q", 2)), .accepted(Self.text("q", 4)), .accepted(Self.text("s", 1)),
                .accepted(Self.text("s", 0)), .accepted(Self.text("s", 2)),
            ])
        #expect(outcome.vodozemacReceivedFromResponder == [.accepted(Self.text("r", 0)), .accepted(Self.text("r", 1))])
    }

    /// The decisions a scenario collected.
    private struct ScenarioDecisions {
        /// What Fabric decided on each message it received, in delivery order.
        let fabricDecisions: [Decision]
        /// What vodozemac decided on each message Fabric sent, in delivery order.
        let peerDecisions: [Decision]
    }

    /// Everything the two scenarios of the both-directions test produced.
    private struct InteropOutcome: Sendable {
        /// vodozemac's decisions on Fabric's messages when Fabric initiated.
        let vodozemacReceived: [Decision]
        /// Fabric's decisions on vodozemac's replies when Fabric initiated.
        let fabricReceivedAsInitiator: [Decision]
        /// Fabric's decisions on vodozemac's messages when vodozemac initiated.
        let fabricReceivedAsResponder: [Decision]
        /// vodozemac's decisions on Fabric's replies when vodozemac initiated.
        let vodozemacReceivedFromResponder: [Decision]
        /// Every twin disagreement.
        let disagreements: [String]
    }

    /// Fabric (Alice) creates an outbound session to a vodozemac account (Bob) and they talk over three
    /// ratchet turns with skipped, reordered, replayed and corrupted deliveries both ways.
    private static func fabricInitiates(
        account: OlmAccountSecrets, twin: OlmTwin, using generator: inout SplitMix64
    ) async throws -> ScenarioDecisions {
        let vodozemac = twin.vodozemac
        let bob = try await vodozemac.newAccount(oneTimeKeys: 1)
        var alice = try Olm.createOutbound(
            account, peerIdentity: bob.identityKey, peerOneTimeKey: bob.oneTimeKeys[0], using: &generator)
        var sent: [OlmCiphertext] = []
        for number in 0..<5 {
            let encryption = try await twin.encrypt(alice, text("f", number), label: "Fabric sends f\(number)", using: &generator)
            alice = encryption.successor
            sent.append(encryption.message)
        }
        let first = try await vodozemac.inbound(
            to: bob, from: account.identityKey.publicKey, body: sent[2].bytes, isolation: .inPlace)
        let bobSession = try first.handle()
        var peerDecisions = [first.decision]
        for message in [sent[0], sent[4], sent[1], sent[2], try corrupted(sent[3]), sent[3]] {
            peerDecisions.append(
                try await vodozemac.decrypt(bobSession, type: message.type, body: message.bytes, isolation: .inPlace).decision)
        }
        var replies: [OlmCiphertext] = []
        for number in 0..<4 {
            replies.append(try await vodozemac.encrypt(bobSession, text("v", number)))
        }
        var fabricDecisions: [Decision] = []
        for (label, message) in [
            ("v1", replies[1]), ("v0", replies[0]), ("v1 replayed", replies[1]), ("v2 corrupted", try corrupted(replies[2])),
            ("v3", replies[3]), ("v2", replies[2]),
        ] {
            let step = try await twin.decrypt(alice, message, label: "Fabric receives \(label)")
            fabricDecisions.append(step.decision)
            alice = step.successor ?? alice
        }
        for number in 0..<3 {
            let encryption = try await twin.encrypt(alice, text("g", number), label: "Fabric sends g\(number)", using: &generator)
            alice = encryption.successor
            peerDecisions.append(
                try await vodozemac.decrypt(
                    bobSession, type: encryption.message.type, body: encryption.message.bytes, isolation: .inPlace
                ).decision)
            let reply = try await vodozemac.encrypt(bobSession, text("w", number))
            let step = try await twin.decrypt(alice, reply, label: "Fabric receives w\(number)")
            fabricDecisions.append(step.decision)
            alice = step.successor ?? alice
        }
        return ScenarioDecisions(fabricDecisions: fabricDecisions, peerDecisions: peerDecisions)
    }

    /// A vodozemac account (Alice) creates an outbound session to Fabric (Bob), whose first delivery is a
    /// later pre-key message, followed by skipped, replayed and corrupted messages and two ratchet turns.
    private static func vodozemacInitiates(
        account: OlmAccountSecrets, oneTimeKey: Curve25519PrivateKey, twin: OlmTwin, using generator: inout SplitMix64
    ) async throws -> ScenarioDecisions {
        let vodozemac = twin.vodozemac
        let alice = try await vodozemac.newAccount(oneTimeKeys: 0)
        let aliceSession = try await vodozemac.outbound(
            from: alice, identity: account.identityKey.publicKey, oneTimeKey: oneTimeKey.publicKey
        ).handle()
        var sent: [OlmCiphertext] = []
        for number in 0..<5 {
            sent.append(try await vodozemac.encrypt(aliceSession, text("q", number)))
        }
        let creation = try await twin.createInbound(
            account, oneTimeKey: oneTimeKey, from: alice.identityKey, bytes: sent[3].bytes, label: "Fabric creates from q3")
        guard var bob = creation.session else {
            throw OracleError.refused("Fabric refused the first pre-key message")
        }
        var fabricDecisions = [creation.decision]
        for (label, message) in [
            ("q0", sent[0]), ("q1", sent[1]), ("q3 replayed", sent[3]), ("q2 corrupted", try corrupted(sent[2])),
            ("q2", sent[2]), ("q4", sent[4]),
        ] {
            let step = try await twin.decrypt(bob, message, label: "Fabric receives \(label)")
            fabricDecisions.append(step.decision)
            bob = step.successor ?? bob
        }
        var peerDecisions: [Decision] = []
        for number in 0..<2 {
            let encryption = try await twin.encrypt(bob, text("r", number), label: "Fabric replies r\(number)", using: &generator)
            bob = encryption.successor
            peerDecisions.append(
                try await vodozemac.decrypt(
                    aliceSession, type: encryption.message.type, body: encryption.message.bytes, isolation: .inPlace
                ).decision)
        }
        var later: [OlmCiphertext] = []
        for number in 0..<3 {
            later.append(try await vodozemac.encrypt(aliceSession, text("s", number)))
        }
        for (label, message) in [("s1", later[1]), ("s0", later[0]), ("s2", later[2])] {
            let step = try await twin.decrypt(bob, message, label: "Fabric receives \(label)")
            fabricDecisions.append(step.decision)
            bob = step.successor ?? bob
        }
        return ScenarioDecisions(fabricDecisions: fabricDecisions, peerDecisions: peerDecisions)
    }
}
