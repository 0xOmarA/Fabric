internal import FabricCore

/// The spec's glare rule (ES 1.6.4, V6): when both sides of a room call each other at once, the call with the
/// lesser `call_id`, compared by bytes, survives and the other side hangs up its own and answers it.
///
/// While this device is still preparing its offer nothing has been sent, so the incoming invite always wins
/// (rule 1); once its invite is out, the bytewise comparison decides (rule 2), the same way on both sides, so
/// both converge on one call.
enum GlareResolver {
    /// What a session in `stage` does with an incoming invite `incoming` while its own call is `own`.
    static func resolve(own: CallID, incoming: CallID, stage: GlareStage) -> GlareOutcome {
        switch stage {
        case .ownOfferUnsent:
            .answerIncoming
        case .ownInviteSent:
            incoming < own ? .answerIncoming : .keepOwn
        }
    }
}

/// How far this device's own call is when the other side's invite arrives.
enum GlareStage: Sendable, Equatable {
    /// Still preparing: no invite was sent.
    case ownOfferUnsent
    /// The invite was submitted.
    case ownInviteSent
}

/// The outcome of glare.
enum GlareOutcome: Sendable, Equatable {
    /// Abandon or hang up the own call and answer the incoming one.
    case answerIncoming
    /// Keep the own call; the other side will hang up its call and answer this one.
    case keepOwn
}
