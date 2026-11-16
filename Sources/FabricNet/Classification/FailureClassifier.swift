package import FabricAPI
import FabricCore
import FabricJSON

/// Turns every transport outcome into a success or exactly one `NetworkFailure` (ES 1.3.4, backbone 5.1, B5).
///
/// A pure function: the HTTP status decides before the body, so an HTML 429 or 502 page from a proxy
/// classifies correctly and never reaches the JSON parser; error codes only refine 4xx answers; URLSession
/// metrics, not guesses, decide whether a lost request can have been processed (E10).
///
/// ```swift
/// let verdict = FailureClassifier.classify(outcome, context: ClassificationContext(
///     effect: .read, authorization: .token(generation), family: .matrix))
/// ```
package enum FailureClassifier {
    /// The verdict for `outcome` of a request described by `context`.
    package static func classify(_ outcome: TransportOutcome, context: ClassificationContext) -> Classified {
        switch outcome {
        case .cancelledByFabric(.networkEpoch):
            .failure(.connectivity(.networkChanged))
        case .cancelledByFabric(.caller), .cancelledByFabric(.yield):
            .failure(.cancelled)
        case .transportError(let code, let start):
            .failure(transportFailure(code, start: start, effect: context.effect))
        case .response(let response):
            classify(response, context: context)
        }
    }

    /// A URL-loading failure: a local file fault whenever it happened; before the request started it is
    /// connectivity whatever the effect; after, a read lost its answer and a write has an unknown outcome.
    private static func transportFailure(_ code: TransportErrorCode, start: RequestStart, effect: EffectClass)
        -> NetworkFailure
    {
        switch (code, start, effect) {
        case (.stagedFileUnreadable, _, _):
            .localFault(.unreadableStagedFile)
        case (.destinationUnwritable, _, _):
            .localFault(.unclassifiedTransportOutcome)
        case (.responseTooLarge(let limit), _, .read):
            .protocolViolation(.tooLarge(limit: limit))
        case (_, .notStarted, _):
            notStartedFailure(code)
        case (_, .started, .read):
            .connectivity(.lostAfterSend)
        case (_, .started, .idempotentWrite), (_, .started, .nonIdempotentWrite):
            .outcomeUnknown(outcomeCause(of: code))
        }
    }

    /// The connectivity reason of a request that never left the machine.
    private static func notStartedFailure(_ code: TransportErrorCode) -> NetworkFailure {
        switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: .connectivity(.noPath)
        case .cannotFindHost, .dnsLookupFailed: .connectivity(.dns)
        /* A connection that closed before the request left is, for the policy, a refusal: the server never
           saw the request. */
        case .cannotConnectToHost, .networkConnectionLost: .connectivity(.refused)
        case .tls(let failure): .connectivity(.tls(failure))
        case .timedOut: .connectivity(.connectTimeout)
        case .badServerResponse, .cannotParseResponse, .other, .notURLLoading: .localFault(.unclassifiedTransportOutcome)
        case .stagedFileUnreadable: .localFault(.unreadableStagedFile)
        case .destinationUnwritable: .localFault(.unclassifiedTransportOutcome)
        case .responseTooLarge(let limit): .protocolViolation(.tooLarge(limit: limit))
        }
    }

    /// What is known about a write whose answer was lost after it started.
    private static func outcomeCause(of code: TransportErrorCode) -> OutcomeUnknownCause {
        switch code {
        case .timedOut: .timedOutAfterSend
        case .badServerResponse, .cannotParseResponse, .responseTooLarge: .truncatedResponse
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .cannotFindHost, .dnsLookupFailed,
            .cannotConnectToHost, .tls, .networkConnectionLost, .stagedFileUnreadable, .destinationUnwritable, .other,
            .notURLLoading:
            .connectionLostAfterSend
        }
    }

    /// An HTTP answer: a 2xx is a success; anything else is the one failure `AnswerClassifier` reads from it, the rule
    /// FabricAPI holds so the in-memory server classifies its answers by it too (ES 1.3.4).
    private static func classify(_ response: TransportResponse, context: ClassificationContext) -> Classified {
        guard !(200..<300).contains(response.status) else {
            return .success(response)
        }
        return .failure(AnswerClassifier.failure(of: response.http, credentials: response.credentials, context: context))
    }
}
