internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
package import FabricJSON

/// A flow's machine state as persisted: the phase and the digests of the peer messages already processed.
///
/// The transition table's first rule ("a duplicate event, same type and content for the flow, is ignored") is
/// applied here, before the machine sees the message, so a re-delivered or duplicated event never reads as an
/// unexpected message and cancels the flow (verification report mode 10). A peer message the phase ignores (the
/// losing start of two simultaneous starts) is remembered too, so its re-delivery later is not unexpected; a
/// message from another sender is never remembered, so nobody else can pre-empt a peer message. Digests cover
/// the sender, the event type and the canonical content; the newest 32 are kept, more than any flow exchanges.
///
/// ```swift
/// let step = state.applying(.message(received), context: context)
/// store(step.state); execute(step.transition.effects)
/// ```
package struct VerificationFlowState: Sendable, Equatable {
    /// The digests kept.
    static let seenLimit = 32

    /// The phase.
    package let phase: VerificationPhase
    /// Digests of the peer messages processed, oldest first.
    package let seen: [MessageDigest]

    /// A state from its parts.
    package init(phase: VerificationPhase, seen: [MessageDigest]) {
        self.phase = phase
        self.seen = seen
    }

    /// The state after `input`, with the transition the machine computed (or a `duplicate` disposition).
    package func applying(_ input: VerificationInput, context: VerificationContext) -> FlowStep {
        guard case .message(let message) = input else {
            let transition = VerificationMachine.transition(phase, input, context: context)
            return FlowStep(state: VerificationFlowState(phase: transition.phase, seen: seen), transition: transition)
        }
        let digest = MessageDigest(message)
        guard !seen.contains(digest) else {
            let transition = VerificationTransition(phase: phase, effects: [], fixedPeer: nil, disposition: .duplicate, progress: .unchanged)
            return FlowStep(state: self, transition: transition)
        }
        let transition = VerificationMachine.transition(phase, input, context: context)
        let remembered: [MessageDigest]
        switch transition.disposition {
        case .applied, .ignored(.notApplicable): remembered = Array((seen + [digest]).suffix(Self.seenLimit))
        case .duplicate, .ignored(.foreignSender), .ignored(.flowClosed): remembered = seen
        }
        return FlowStep(state: VerificationFlowState(phase: transition.phase, seen: remembered), transition: transition)
    }
}

/// One step of a flow: the next state and the transition that produced it.
package struct FlowStep: Sendable, Equatable {
    /// The next state.
    package let state: VerificationFlowState
    /// The transition.
    package let transition: VerificationTransition

    /// A step from its parts.
    package init(state: VerificationFlowState, transition: VerificationTransition) {
        self.state = state
        self.transition = transition
    }
}

/// The first 16 bytes of SHA-256 over a message's sender, event type and canonical content.
package struct MessageDigest: Sendable, Hashable, JSONCodable {
    /// The digest bytes.
    package let bytes: [UInt8]

    /// The digest of `message`.
    package init(_ message: PeerMessage) {
        let header = Array(message.sender.rawValue.utf8) + [0x0A] + Array(message.body.type.wireValue.utf8) + [0x0A]
        bytes = Array(SHA256Digest.hash(header + message.canonicalContent).prefix(16))
    }

    /// Decodes the unpadded Base64 form.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let decoded = try? Base64.decode(try json.string()), decoded.count == 16 else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.verification.digest")))
        }
        bytes = decoded
    }

    /// The unpadded Base64 form.
    package func jsonValue() -> JSONValue {
        .string(Base64.encode(bytes))
    }
}
