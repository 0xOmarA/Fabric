import FabricCore
import FabricCrypto
import FabricTestTime

/// Two Fabric Olm sessions talking to each other, for the unit suites. Weaker oracle: Fabric against
/// itself; the vodozemac suites in `FabricInteropTests` check the same behaviour against an implementation
/// Fabric did not write.
struct OlmPair {
    /// The initiator's session.
    var alice: OlmSessionState
    /// The responder's session, once created from Alice's first pre-key message.
    var bob: OlmSessionState

    /// Alice's device keys.
    let aliceAccount: OlmAccountSecrets
    /// Bob's device keys.
    let bobAccount: OlmAccountSecrets

    /// Establishes a session from Alice to Bob with keys drawn from `generator`, delivering Alice's first
    /// message and, when `replied`, one reply from Bob so both sides are established.
    static func established(using generator: inout SplitMix64, replied: Replied = .yes) throws -> OlmPair {
        let aliceAccount = try OlmAccountSecrets.generate(using: &generator)
        let bobAccount = try OlmAccountSecrets.generate(using: &generator)
        let oneTimeKey = try Curve25519PrivateKey.generate(using: &generator)
        let outbound = try Olm.createOutbound(
            aliceAccount, peerIdentity: bobAccount.identityKey.publicKey, peerOneTimeKey: oneTimeKey.publicKey,
            using: &generator)
        let first = try Olm.encrypt(outbound, Array("hello".utf8), using: &generator)
        guard case .preKey(let preKey) = first.message else {
            throw PairError.unexpectedMessageType
        }
        let inbound = try Olm.createInbound(
            bobAccount, peerIdentity: aliceAccount.identityKey.publicKey, message: preKey, oneTimeKey: oneTimeKey)
        var pair = OlmPair(
            alice: first.successor, bob: inbound.session, aliceAccount: aliceAccount, bobAccount: bobAccount)
        if replied == .yes {
            let reply = try Olm.encrypt(pair.bob, Array("reply".utf8), using: &generator)
            pair.bob = reply.successor
            pair.alice = try Olm.decrypt(pair.alice, reply.message).successor
        }
        return pair
    }

    /// Whether `established` delivers a reply from Bob.
    enum Replied {
        /// Bob replies once.
        case yes
        /// Only Alice's first message is delivered.
        case no
    }

    /// Failures of the pair set-up itself.
    enum PairError: Error {
        /// The first message of a new outbound session was not a pre-key message.
        case unexpectedMessageType
    }
}
