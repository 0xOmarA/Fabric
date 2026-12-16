import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestTime

/// Runs each Fabric Olm operation a second time on a vodozemac twin built from the same state, and
/// records every difference: the decision, the plaintext, the produced bytes and the successor state.
///
/// This is the strongest form of the L2 oracle (EI 4.1): vodozemac decides from exactly Fabric's state,
/// so an agreement says Fabric's ratchet, limits and codecs are vodozemac's, not only that the two can talk.
final class OlmTwin {
    /// The oracle.
    let vodozemac: Vodozemac
    /// Disagreements found so far, in order.
    private(set) var disagreements: [String] = []

    /// A checker over `vodozemac`.
    init(vodozemac: Vodozemac) {
        self.vodozemac = vodozemac
    }

    /// Fabric decrypts `message` with `state`; the twin decrypts the same bytes from the same state.
    func decrypt(_ state: OlmSessionState, _ message: OlmCiphertext, label: String) async throws -> TwinStep {
        let fabric = Result { try Olm.decrypt(state, message) }
        let twin = try await vodozemac.twinSession(of: state)
        let verdict = try await vodozemac.decrypt(twin, type: message.type, body: message.bytes, isolation: .inPlace)
        let fabricDecision = Decision.of { try fabric.get().plaintext.revealed }
        record(label, fabric: fabricDecision, vodozemac: verdict.decision)
        guard case .success(let decryption) = fabric else {
            return TwinStep(decision: fabricDecision, successor: nil)
        }
        try await compareState(of: twin, with: decryption.successor, label: label)
        return TwinStep(decision: fabricDecision, successor: decryption.successor)
    }

    /// Fabric decrypts raw `bytes` claimed to be of `type` with `state`; the twin decides the same bytes.
    func decide(_ state: OlmSessionState, type: OlmMessageType, bytes: [UInt8], label: String) async throws -> Decision {
        let fabric = Decision.of {
            let message: OlmCiphertext =
                switch type {
                case .preKey: .preKey(try OlmPreKeyMessage(decoding: bytes))
                case .normal: .normal(try OlmMessage(decoding: bytes))
                }
            return try Olm.decrypt(state, message).plaintext.revealed
        }
        let twin = try await vodozemac.twinSession(of: state)
        let verdict = try await vodozemac.decrypt(twin, type: type, body: bytes, isolation: .copy)
        record(label, fabric: fabric, vodozemac: verdict.decision)
        return fabric
    }

    /// Fabric encrypts with `state`; when the sending chain exists (no new random ratchet key is needed)
    /// the twin encrypts the same plaintext and must produce the same bytes and successor.
    func encrypt(_ state: OlmSessionState, _ plaintext: [UInt8], label: String, using generator: inout SplitMix64)
        async throws -> OlmEncryption
    {
        let encryption = try Olm.encrypt(state, plaintext, using: &generator)
        guard case .active = state.ratchet.sending else {
            return encryption
        }
        let twin = try await vodozemac.twinSession(of: state)
        let produced = try await vodozemac.encrypt(twin, plaintext)
        if produced != encryption.message {
            disagreements.append("\(label): vodozemac produced other bytes")
        }
        try await compareState(of: twin, with: encryption.successor, label: label)
        return encryption
    }

    /// Fabric creates an inbound session from a pre-key message; a twin of Fabric's account (the same
    /// identity and one-time key) does the same.
    func createInbound(
        _ account: OlmAccountSecrets, oneTimeKey: Curve25519PrivateKey, from sender: Curve25519PublicKey, bytes: [UInt8],
        label: String
    ) async throws -> TwinCreation {
        let fabric = Result { () throws -> InboundCreation in
            try Olm.createInbound(
                account, peerIdentity: sender, message: try OlmPreKeyMessage(decoding: bytes), oneTimeKey: oneTimeKey)
        }
        let twinAccount = try await vodozemac.twinAccount(of: account, oneTimeKeys: [oneTimeKey])
        let verdict = try await vodozemac.inbound(to: twinAccount, from: sender, body: bytes, isolation: .copy)
        let fabricDecision = Decision.of { try fabric.get().plaintext.revealed }
        record(label, fabric: fabricDecision, vodozemac: verdict.decision)
        guard case .success(let creation) = fabric else {
            return TwinCreation(decision: fabricDecision, session: nil)
        }
        if case .accepted(_, let handle?) = verdict {
            try await compareState(of: handle, with: creation.session, label: label)
        }
        return TwinCreation(decision: fabricDecision, session: creation.session)
    }

    /// Records a difference between the two decisions.
    func record(_ label: String, fabric: Decision, vodozemac: Decision) {
        if fabric != vodozemac {
            disagreements.append("\(label): Fabric \(fabric), vodozemac \(vodozemac)")
        }
    }

    /// Records a difference between the twin's state and Fabric's successor.
    private func compareState(of twin: Int64, with successor: OlmSessionState, label: String) async throws {
        let twinState = try await vodozemac.state(of: twin)
        if twinState != OlmStateJSON.value(of: successor) {
            disagreements.append("\(label): successor states differ")
        }
    }
}

/// The outcome of one twin-checked decryption.
struct TwinStep {
    /// Fabric's decision.
    let decision: Decision
    /// Fabric's successor when it accepted.
    let successor: OlmSessionState?
}

/// The outcome of one twin-checked inbound creation.
struct TwinCreation {
    /// Fabric's decision.
    let decision: Decision
    /// Fabric's new session when it accepted.
    let session: OlmSessionState?
}
