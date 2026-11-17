package import FabricAPI
internal import FabricJSON

/// The `NetworkFailure` a test double reports for a server's HTTP error answer or connection fault (ES 1.3.4). An error
/// answer is classified by the app's own rule, FabricAPI's `AnswerClassifier`, which FabricNet's `FailureClassifier` runs
/// for every real request: before 2026-11-16 this was a copy of it that already differed (a 403 `M_UNKNOWN_TOKEN` ended
/// the session here and not in the app, an `M_LIMIT_EXCEEDED` without a 429 was a rejection, `Retry-After` was ignored,
/// a 413 without a body and a 404 `M_UNKNOWN` read otherwise), so a test of session ends or rate limits tested the copy.
/// Shared by `MemoryHomeserver`'s `RequestSender` conformance and FabricTestDoubles' `FakeRequestSender`.
package enum ServerAnswerClassification {
    /// The failure an answer with a non-2xx `status`, `headers` and `body` stands for, by the app's rule, for a request
    /// of `family` that carried the stored token: the token the in-memory server sees is always the one Fabric sent.
    package static func failure(
        status: Int, headers: ResponseHeaders = ResponseHeaders(fields: []), body: [UInt8], family: EndpointFamily = .matrix
    ) -> NetworkFailure {
        AnswerClassifier.failure(
            of: HTTPResponse(status: status, headers: headers, body: .memory(body)), credentials: .asSent,
            context: ClassificationContext(effect: .read, authorization: .token(.initial), family: family))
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
