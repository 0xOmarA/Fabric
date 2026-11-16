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

    /// An HTTP answer, by the rows of ES 1.3.4 in order.
    private static func classify(_ response: TransportResponse, context: ClassificationContext) -> Classified {
        let status = response.status
        if (200..<300).contains(status) {
            return .success(response)
        }
        let body = ErrorBodyReader(response: response)
        if status == 429 || body.isRateLimit {
            return .failure(.rateLimited(retryAfter: body.retryAfter))
        }
        switch status {
        case 501:
            return .failure(.rejected(.unrecognized, status: status))
        case 500...599:
            return .failure(.serverUnavailable(status: status))
        case 400...499:
            return .failure(clientError(status: status, body: body, credentials: response.credentials, context: context))
        default:
            return .failure(.protocolViolation(.malformed(unexpectedStatus(status))))
        }
    }

    /// A 4xx answer: a refusal by a redirect target that never saw the token, UIA, token rejection, restriction,
    /// OAuth grants, then the error code.
    ///
    /// A 401 or 403 from a server the transport withheld `Authorization` from (a cross-origin redirect, ES 1.3.3)
    /// says nothing about the account's token or standing, so it is a plain rejection: it can never end the
    /// session (`tokenRejected`), restrict the account or start interactive authentication.
    private static func clientError(
        status: Int, body: ErrorBodyReader, credentials: CredentialDelivery, context: ClassificationContext
    ) -> NetworkFailure {
        if credentials == .withheldOnRedirect, status == 401 || status == 403 {
            return .rejected(body.matrixError.map { kind(of: $0.kind, status: status) } ?? .noMatrixBody, status: status)
        }
        if status == 401, context.family != .identity, let challenge = body.challenge {
            return .interactiveAuthRequired(challenge)
        }
        switch context.family {
        case .oauthToken(let grant):
            return oauthError(status: status, body: body, grant: grant)
        case .oauthOther:
            return oauthError(status: status, body: body, grant: .other)
        case .matrix:
            return matrixError(status: status, body: body, authorization: context.authorization)
        case .identity:
            return identityError(status: status, body: body)
        }
    }

    /// A 4xx from an identity server (identity-service-api.md "Authentication", "Terms of service"): any 401 is the
    /// identity token's rejection, which the identity session answers by registering again; `M_TERMS_NOT_SIGNED`
    /// and every other code keep their kind; no answer here ever touches the homeserver's credentials or reads as a
    /// UIA challenge or an account restriction.
    private static func identityError(status: Int, body: ErrorBodyReader) -> NetworkFailure {
        switch (status, body.matrixError?.kind) {
        case (401, _):
            return .authentication(.identityTokenRejected)
        case (404, .none), (405, .none):
            return .rejected(.unrecognized, status: status)
        case (_, .some(let kind)):
            return .rejected(kind, status: status)
        case (_, .none):
            return .rejected(.noMatrixBody, status: status)
        }
    }

    /// A 4xx from a Client-Server endpoint. The error code decides, except `M_UNKNOWN`, whose status decides
    /// (`kind(of:status:)`); a 401 `M_UNKNOWN` is therefore `.rejected(.unauthorized, status: 401)`, never a
    /// rejected token, which only `M_UNKNOWN_TOKEN` and a 401 without a Matrix body are (backbone 5.1).
    private static func matrixError(status: Int, body: ErrorBodyReader, authorization: AuthorizationUsed)
        -> NetworkFailure
    {
        switch (status, body.matrixError.map { kind(of: $0.kind, status: status) }, authorization) {
        case (_, .some(.userLocked), _):
            return .authentication(.accountRestricted(.locked, reason: body.matrixError?.message))
        case (_, .some(.userSuspended), _):
            return .authentication(.accountRestricted(.suspended, reason: body.matrixError?.message))
        case (401, .some(.unknownToken(let softLogout)), .token(let generation)):
            return .authentication(.tokenRejected(generation: generation, softLogout: softLogout))
        case (401, .none, .token(let generation)):
            return .authentication(.tokenRejected(generation: generation, softLogout: .hard))
        case (404, .none, _), (405, .none, _):
            return .rejected(.unrecognized, status: status)
        case (413, .none, _):
            /* A proxy in front of the server (nginx's `client_max_body_size`, 1 MB by default) refused the body before
               the server saw it: too large, with no limit named. */
            return .rejected(.tooLarge, status: status)
        case (_, .some(let kind), _):
            return .rejected(kind, status: status)
        case (_, .none, _):
            return .rejected(.noMatrixBody, status: status)
        }
    }

    /// A 4xx from an OAuth endpoint: `invalid_grant` on a refresh grant ends the refresh token.
    private static func oauthError(status: Int, body: ErrorBodyReader, grant: TokenGrantKind) -> NetworkFailure {
        switch (body.oauthError?.error, grant) {
        case (.some(.invalidGrant), .refresh):
            return .authentication(.refreshRejected)
        case (.some(let code), _):
            return .rejected(.oauth(code), status: status)
        case (.none, _):
            if let error = body.matrixError {
                return .rejected(kind(of: error.kind, status: status), status: status)
            }
            return status == 404 || status == 405
                ? .rejected(.unrecognized, status: status) : .rejected(.noMatrixBody, status: status)
        }
    }

    /// The kind a 4xx Matrix error stands for: its error code, except `M_UNKNOWN`, for which the spec tells
    /// clients to prefer the HTTP status (client-server-api `_index.md`, "Standard error response"; ES 1.3.4).
    /// Servers answer `404 M_UNKNOWN` ("Not a known room"), and callers that look for "not found" match the
    /// kind. A 400 and every other 4xx stay `.unknown`: the spec reads a 400 as an invalid request, which no
    /// narrower kind names. Any other code keeps its kind whatever the status (`400 M_NOT_FOUND` is not found).
    private static func kind(of kind: MatrixErrorKind, status: Int) -> MatrixErrorKind {
        guard case .unknown = kind else {
            return kind
        }
        switch status {
        case 401: return .unauthorized
        case 403: return .forbidden
        case 404: return .notFound
        case 405: return .unrecognized
        case 413: return .tooLarge
        default: return .unknown
        }
    }

    /// The decoding error that stands for a status no rule expects (an unfollowed 3xx, a 1xx).
    private static func unexpectedStatus(_ status: Int) -> JSONDecodingError {
        JSONDecodingError(path: [], failure: .constraint(JSONConstraintViolation(rule: "response.status.\(status)")))
    }
}

/// The error-relevant parts of a non-2xx body, parsed only when the body is JSON: the `Content-Type` says
/// so or the first non-blank byte is `{` (ES 1.3.4), so an HTML page never reaches the parser.
private struct ErrorBodyReader {
    /// The Matrix error, when the body is one.
    let matrixError: MatrixErrorBody?
    /// The OAuth error, when the body is one.
    let oauthError: OAuthErrorBody?
    /// The UIA challenge, when the body carries `flows`.
    let challenge: UIAChallenge?
    /// The `Retry-After` header as a delay: delta seconds, or an HTTP date minus the response's `Date`.
    let headerDelay: Duration?

    /// Reads `response`.
    init(response: TransportResponse) {
        let delay = RetryAfterHeader.delay(in: response.headers)
        headerDelay = delay
        let root = Self.jsonRoot(of: response)
        matrixError = root.flatMap { try? MatrixErrorBody(json: $0, retryAfterHeader: delay) }
        oauthError = root.flatMap { try? OAuthErrorBody(json: $0) }
        challenge = root.flatMap { $0["flows"] == nil ? nil : try? UIAChallenge(json: $0) }
    }

    /// Whether the body is `M_LIMIT_EXCEEDED`.
    var isRateLimit: Bool {
        guard case .limitExceeded = matrixError?.kind else {
            return false
        }
        return true
    }

    /// The server's delay: the header, else `retry_after_ms`, else none.
    var retryAfter: Duration? {
        guard case .limitExceeded(let delay) = matrixError?.kind else {
            return headerDelay
        }
        return delay.duration
    }

    /// The parsed top-level value of a JSON body, or `nil` for anything else.
    private static func jsonRoot(of response: TransportResponse) -> JSONView? {
        guard case .memory(let bytes) = response.body else {
            return nil
        }
        let declaredJSON = response.headers.value(of: "Content-Type").map { $0.lowercased().contains("json") } ?? false
        let startsAsObject = bytes.first { !Self.isBlank($0) } == UInt8(ascii: "{")
        guard declaredJSON || startsAsObject else {
            return nil
        }
        return try? JSONDocument.parse(bytes).root
    }

    /// JSON whitespace.
    private static func isBlank(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09
    }
}

/// Reading `Retry-After` (RFC 9110 section 10.2.3).
enum RetryAfterHeader {
    /// The delay the header names: whole seconds, or an HTTP date measured against the response's own `Date`
    /// header (the homeserver's clock, Law 14); `nil` when absent, malformed, or a date without a `Date`.
    static func delay(in headers: ResponseHeaders) -> Duration? {
        guard let value = headers.value(of: "Retry-After")?.trimmingASCIIBlanks, !value.isEmpty else {
            return nil
        }
        if value.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) {
            return Int64(value).map { .seconds($0) }
        }
        guard let target = HTTPDate.parse(value), let now = HTTPDate.serverDate(in: headers) else {
            return nil
        }
        return max(.zero, now.duration(to: target))
    }
}

/// Trimming header values without a locale.
extension String {
    /// The text without leading and trailing spaces and tabs.
    fileprivate var trimmingASCIIBlanks: String {
        let scalars = unicodeScalars
        let start = scalars.firstIndex { $0 != " " && $0 != "\t" } ?? scalars.endIndex
        let end = scalars.lastIndex { $0 != " " && $0 != "\t" }.map { scalars.index(after: $0) } ?? start
        return start < end ? String(scalars[start..<end]) : ""
    }
}
