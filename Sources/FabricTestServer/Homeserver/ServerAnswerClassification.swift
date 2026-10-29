package import FabricAPI
import FabricJSON

/// The `NetworkFailure` a test double reports for a server's HTTP error answer or connection fault, following ES
/// 1.3.4 in the cases unit tests of other packages need, without FabricNet: the real rules and their tests are
/// FabricNet's `FailureClassifier`, which runtime compositions reach through `MemoryTransport`. Shared by
/// `MemoryHomeserver`'s `RequestSender` conformance and FabricTestDoubles' `FakeRequestSender`.
package enum ServerAnswerClassification {
    /// The failure an answer with a non-2xx `status` and `body` stands for: the status first, then the Matrix error
    /// body.
    package static func failure(status: Int, body: [UInt8]) -> NetworkFailure {
        let document = try? JSONDocument.parse(body)
        let flows = document.flatMap { try? UIAChallenge(json: $0.root) }
        let error = document.flatMap { try? MatrixErrorBody(json: $0.root) }
        switch (status, flows, error?.kind) {
        case (429, _, .some(.limitExceeded(let delay))): return .rateLimited(retryAfter: delay.duration)
        case (429, _, _): return .rateLimited(retryAfter: nil)
        case (501, _, _): return .rejected(.unrecognized, status: status)
        case (500...599, _, _): return .serverUnavailable(status: status)
        case (401, .some(let challenge), _): return .interactiveAuthRequired(challenge)
        case (_, _, .some(.unknownToken(let softLogout))):
            return .authentication(.tokenRejected(generation: .initial, softLogout: softLogout))
        case (_, _, .some(.userLocked)): return .authentication(.accountRestricted(.locked, reason: error?.message))
        case (_, _, .some(.userSuspended)):
            return .authentication(.accountRestricted(.suspended, reason: error?.message))
        case (_, _, .some(let kind)): return .rejected(kind, status: status)
        case (401, _, _): return .authentication(.tokenRejected(generation: .initial, softLogout: .hard))
        case (404, _, _), (405, _, _): return .rejected(.unrecognized, status: status)
        default: return .rejected(.noMatrixBody, status: status)
        }
    }

    /// The failure a connection fault stands for, given what repeating the request does: before the request left it is
    /// connectivity; after, a read lost its answer and a write has an unknown outcome.
    package static func failure(_ fault: ServerFault, effect: EffectClass) -> NetworkFailure {
        switch (fault, effect) {
        case (.notConnected, _):
            .connectivity(.noPath)
        case (.connectionLost, .read), (.timedOut, .read):
            .connectivity(.lostAfterSend)
        case (.connectionLost, .idempotentWrite), (.connectionLost, .nonIdempotentWrite):
            .outcomeUnknown(.connectionLostAfterSend)
        case (.timedOut, .idempotentWrite), (.timedOut, .nonIdempotentWrite):
            .outcomeUnknown(.timedOutAfterSend)
        }
    }
}
