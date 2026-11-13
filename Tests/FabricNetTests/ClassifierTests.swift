import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import Foundation
import Testing

/// The classification table of ES 1.3.4, one recorded outcome per row: the wire shapes tuwunel, a reverse
/// proxy and URLSession produce (an nginx HTML 429 and 502, tuwunel's `M_LIMIT_EXCEEDED` with
/// `retry_after_ms`, a refused connection without a request start, a black-holed request that timed out
/// after it started, an OAuth `invalid_grant`).
struct ClassifierTests {
    /// Every row maps its recorded outcome to exactly the failure (or success) the table names.
    @Test(arguments: ClassifierCase.table)
    func classifierTableOnRecordedOutcomes(_ row: ClassifierCase) {
        // Arrange
        let context = ClassificationContext(effect: row.effect, authorization: row.authorization, family: row.family)

        // Act
        let verdict = FailureClassifier.classify(row.outcome, context: context)

        // Assert
        #expect(Verdict(verdict) == row.expected, "\(row.name)")
    }

    /// A `Retry-After` date is measured against the response's own `Date`, never the local clock (Law 14).
    @Test func retryAfterHttpDateUsesServerDate() {
        // Arrange
        let outcome = ClassifierCase.response(
            429, headers: ["Retry-After": "Sun, 06 Nov 1994 08:50:17 GMT", "Date": "Sun, 06 Nov 1994 08:49:37 GMT"])
        let context = ClassificationContext(effect: .read, authorization: .none, family: .matrix)

        // Act
        let verdict = FailureClassifier.classify(outcome, context: context)

        // Assert
        #expect(Verdict(verdict) == .failure(.rateLimited(retryAfter: .seconds(40))))
    }

    /// A `Retry-After` date is measured against the newest `Date` when an intermediary repeated it.
    @Test func retryAfterHttpDateUsesTheNewestOfARepeatedServerDate() {
        // Arrange
        let outcome = ClassifierCase.response(
            429, headers: ["Retry-After": "Sun, 06 Nov 1994 08:50:17 GMT", "Date": "Sun, 06 Nov 1994 08:49:27 GMT, Sun, 06 Nov 1994 08:49:37 GMT"])
        let context = ClassificationContext(effect: .read, authorization: .none, family: .matrix)

        // Act
        let verdict = FailureClassifier.classify(outcome, context: context)

        // Assert
        #expect(Verdict(verdict) == .failure(.rateLimited(retryAfter: .seconds(40))))
    }
}

/// One row of the table.
struct ClassifierCase: Sendable, CustomTestStringConvertible {
    /// What the row shows.
    let name: String
    /// The recorded outcome.
    let outcome: TransportOutcome
    /// The request's effect.
    let effect: EffectClass
    /// The credential sent.
    let authorization: AuthorizationUsed
    /// The endpoint family.
    let family: EndpointFamily
    /// The verdict the table names.
    let expected: Verdict

    /// The row's name in the test report.
    var testDescription: String { name }

    /// A row of a Client-Server read sent with generation 7.
    static func row(
        _ name: String, _ outcome: TransportOutcome, effect: EffectClass = .read, authorization: AuthorizationUsed = .token(generation7),
        family: EndpointFamily = .matrix, expected: Verdict
    ) -> ClassifierCase {
        ClassifierCase(name: name, outcome: outcome, effect: effect, authorization: authorization, family: family, expected: expected)
    }

    /// A response outcome; `credentials` says whether a redirect withheld `Authorization` before it.
    static func response(
        _ status: Int, headers: [String: String] = [:], body: String = "", credentials: CredentialDelivery = .asSent
    ) -> TransportOutcome {
        let fields = headers.sorted { $0.key < $1.key }.map { ResponseHeaders.Field(name: $0.key, value: $0.value) }
        return .response(
            TransportResponse(status: status, headers: ResponseHeaders(fields: fields), body: .memory(Array(body.utf8)), credentials: credentials))
    }

    /// The generation the rows send.
    static let generation7: CredentialGeneration = (try? CredentialGeneration(7)) ?? .initial

    /// The nginx error page a proxy answers with.
    static let nginxPage = "<html><head><title>502 Bad Gateway</title></head><body><center><h1>502 Bad Gateway</h1></center></body></html>"

    /// The rows.
    static let table: [ClassifierCase] =
        cancellations + notStarted + lostAfterStart + rateLimits + serverErrors + clientErrors + unknownByStatus + withheldCredentials + oauth
        + others

    /// Fabric's own cancellations.
    static let cancellations: [ClassifierCase] = [
        row("caller cancelled", .cancelledByFabric(.caller), expected: .failure(.cancelled)),
        row("yield cancelled", .cancelledByFabric(.yield), expected: .failure(.cancelled)),
        row("epoch cancelled", .cancelledByFabric(.networkEpoch), expected: .failure(.connectivity(.networkChanged))),
    ]

    /// URL-loading failures with no request start: connectivity whatever the effect.
    static let notStarted: [ClassifierCase] = [
        row("offline", .transportError(.notConnectedToInternet, .notStarted), effect: .nonIdempotentWrite, expected: .failure(.connectivity(.noPath))),
        row("cellular data off", .transportError(.dataNotAllowed, .notStarted), expected: .failure(.connectivity(.noPath))),
        row("roaming off", .transportError(.internationalRoamingOff, .notStarted), expected: .failure(.connectivity(.noPath))),
        row("unknown host", .transportError(.cannotFindHost, .notStarted), expected: .failure(.connectivity(.dns))),
        row("dns failed", .transportError(.dnsLookupFailed, .notStarted), effect: .idempotentWrite, expected: .failure(.connectivity(.dns))),
        row("refused (-1004)", .transportError(.cannotConnectToHost, .notStarted), effect: .nonIdempotentWrite, expected: .failure(.connectivity(.refused))),
        row("untrusted certificate", .transportError(.tls(.certificateUntrusted), .notStarted), expected: .failure(.connectivity(.tls(.certificateUntrusted)))),
        row("handshake failed", .transportError(.tls(.handshake), .notStarted), expected: .failure(.connectivity(.tls(.handshake)))),
        row("connect timeout", .transportError(.timedOut, .notStarted), effect: .nonIdempotentWrite, expected: .failure(.connectivity(.connectTimeout))),
        row("unreadable staged file", .transportError(.stagedFileUnreadable, .notStarted), effect: .idempotentWrite, expected: .failure(.localFault(.unreadableStagedFile))),
        row("error that is not URL loading", .transportError(.notURLLoading, .notStarted), expected: .failure(.localFault(.unclassifiedTransportOutcome))),
    ]

    /// URL-loading failures after the request started: reads lost their answer, writes have an unknown outcome.
    static let lostAfterStart: [ClassifierCase] = [
        row("black-holed read timed out (-1001)", .transportError(.timedOut, .started), expected: .failure(.connectivity(.lostAfterSend))),
        row("read connection lost", .transportError(.networkConnectionLost, .started), expected: .failure(.connectivity(.lostAfterSend))),
        row("read bad response", .transportError(.badServerResponse, .started), expected: .failure(.connectivity(.lostAfterSend))),
        row("read unparseable", .transportError(.cannotParseResponse, .started), expected: .failure(.connectivity(.lostAfterSend))),
        row("send timed out", .transportError(.timedOut, .started), effect: .idempotentWrite, expected: .failure(.outcomeUnknown(.timedOutAfterSend))),
        row("create room lost", .transportError(.networkConnectionLost, .started), effect: .nonIdempotentWrite, expected: .failure(.outcomeUnknown(.connectionLostAfterSend))),
        row("write truncated", .transportError(.badServerResponse, .started), effect: .nonIdempotentWrite, expected: .failure(.outcomeUnknown(.truncatedResponse))),
    ]

    /// Rate limits: status first, then the error code; the longer of the header and the body.
    static let rateLimits: [ClassifierCase] = [
        row("nginx HTML 429 with Retry-After", response(429, headers: ["Content-Type": "text/html", "Retry-After": "30"], body: "<html>Too Many Requests</html>"), expected: .failure(.rateLimited(retryAfter: .seconds(30)))),
        row("tuwunel M_LIMIT_EXCEEDED", response(429, headers: ["Content-Type": "application/json"], body: #"{"errcode":"M_LIMIT_EXCEEDED","error":"Too many requests","retry_after_ms":2000}"#), expected: .failure(.rateLimited(retryAfter: .milliseconds(2000)))),
        row("header wins over retry_after_ms", response(429, headers: ["Content-Type": "application/json", "Retry-After": "7"], body: #"{"errcode":"M_LIMIT_EXCEEDED","retry_after_ms":2000}"#), expected: .failure(.rateLimited(retryAfter: .seconds(7)))),
        row("retry_after_ms longer than the header", response(429, headers: ["Content-Type": "application/json", "Retry-After": "10"], body: #"{"errcode":"M_LIMIT_EXCEEDED","retry_after_ms":12500}"#), expected: .failure(.rateLimited(retryAfter: .milliseconds(12_500)))),
        row("M_LIMIT_EXCEEDED with status 400", response(400, headers: ["Content-Type": "application/json"], body: #"{"errcode":"M_LIMIT_EXCEEDED"}"#), expected: .failure(.rateLimited(retryAfter: nil))),
        row("bare 429", response(429), expected: .failure(.rateLimited(retryAfter: nil))),
    ]

    /// Server errors, HTML pages included.
    static let serverErrors: [ClassifierCase] = [
        row("nginx HTML 502", response(502, headers: ["Content-Type": "text/html"], body: nginxPage), expected: .failure(.serverUnavailable(status: 502))),
        row("503 with JSON", response(503, headers: ["Content-Type": "application/json"], body: #"{"errcode":"M_UNKNOWN"}"#), expected: .failure(.serverUnavailable(status: 503))),
        row("cloudflare 522", response(522, body: "error code: 522"), expected: .failure(.serverUnavailable(status: 522))),
        row("501 not implemented", response(501), expected: .failure(.rejected(.unrecognized, status: 501))),
    ]

    /// Client errors in table order.
    static let clientErrors: [ClassifierCase] = [
        row("404 HTML", response(404, headers: ["Content-Type": "text/html"], body: "<html>Not Found</html>"), expected: .failure(.rejected(.unrecognized, status: 404))),
        row("405 empty", response(405), expected: .failure(.rejected(.unrecognized, status: 405))),
        row("404 M_NOT_FOUND", response(404, headers: ["Content-Type": "application/json"], body: #"{"errcode":"M_NOT_FOUND"}"#), expected: .failure(.rejected(.notFound, status: 404))),
        row("401 M_UNKNOWN_TOKEN soft", response(401, body: #"{"errcode":"M_UNKNOWN_TOKEN","soft_logout":true}"#), expected: .failure(.authentication(.tokenRejected(generation: generation7, softLogout: .soft)))),
        row("401 M_UNKNOWN_TOKEN hard by default", response(401, body: #"{"errcode":"M_UNKNOWN_TOKEN"}"#), expected: .failure(.authentication(.tokenRejected(generation: generation7, softLogout: .hard)))),
        row("401 without a Matrix body", response(401, headers: ["Content-Type": "text/html"], body: "<html>Unauthorized</html>"), expected: .failure(.authentication(.tokenRejected(generation: generation7, softLogout: .hard)))),
        row("401 bare without a token sent", response(401), authorization: .none, expected: .failure(.rejected(.noMatrixBody, status: 401))),
        row("403 M_USER_LOCKED", response(403, body: #"{"errcode":"M_USER_LOCKED"}"#), expected: .failure(.authentication(.accountRestricted(.locked, reason: nil)))),
        row("401 M_USER_SUSPENDED", response(401, body: #"{"errcode":"M_USER_SUSPENDED"}"#), expected: .failure(.authentication(.accountRestricted(.suspended, reason: nil)))),
        row("401 M_USER_LOCKED soft_logout true (the spec's lock)", response(401, body: #"{"errcode":"M_USER_LOCKED","error":"This account has been locked","soft_logout":true}"#), expected: .failure(.authentication(.accountRestricted(.locked, reason: UserText("This account has been locked"))))),
        row("403 M_USER_SUSPENDED soft_logout true", response(403, body: #"{"errcode":"M_USER_SUSPENDED","error":"This account has been suspended","soft_logout":true}"#), expected: .failure(.authentication(.accountRestricted(.suspended, reason: UserText("This account has been suspended"))))),
        row("403 M_USER_LIMIT_EXCEEDED keeps the limit's page and upgrade", response(403, body: #"{"errcode":"M_USER_LIMIT_EXCEEDED","error":"Quota reached","info_uri":"https://example.org/limits","can_upgrade":true}"#), expected: .failure(.rejected(.userLimitExceeded(UserLimit(info: .page(URL(string: "https://example.org/limits")!), upgrade: .raisable)), status: 403))),
        row("403 M_RESOURCE_LIMIT_EXCEEDED keeps the contact and message", response(403, body: #"{"errcode":"M_RESOURCE_LIMIT_EXCEEDED","error":"Monthly users reached","admin_contact":"mailto:admin@example.org"}"#), expected: .failure(.rejected(.resourceLimitExceeded(ResourceLimit(adminContact: UserText("mailto:admin@example.org"), message: UserText("Monthly users reached"))), status: 403))),
        row("403 M_FORBIDDEN", response(403, body: #"{"errcode":"M_FORBIDDEN","error":"nope"}"#), expected: .failure(.rejected(.forbidden, status: 403))),
        row("400 HTML never parsed as JSON", response(400, headers: ["Content-Type": "text/html"], body: #"<html>{"errcode":"M_FORBIDDEN"}</html>"#), expected: .failure(.rejected(.noMatrixBody, status: 400))),
        row("400 text/plain starting with {", response(400, headers: ["Content-Type": "text/plain"], body: #"  {"errcode":"M_BAD_JSON"}"#), expected: .failure(.rejected(.badJson, status: 400))),
    ]

    /// `M_UNKNOWN` takes its kind from the status (client-server-api `_index.md`, "Standard error response"); any
    /// other code keeps its kind whatever the status, and a 401 `M_UNKNOWN` never rejects the token.
    static let unknownByStatus: [ClassifierCase] = [
        row("404 M_UNKNOWN", response(404, headers: ["Content-Type": "application/json"], body: #"{"errcode":"M_UNKNOWN","error":"Not a known room"}"#), expected: .failure(.rejected(.notFound, status: 404))),
        row("403 M_UNKNOWN", response(403, body: #"{"errcode":"M_UNKNOWN"}"#), expected: .failure(.rejected(.forbidden, status: 403))),
        row("405 M_UNKNOWN", response(405, body: #"{"errcode":"M_UNKNOWN"}"#), expected: .failure(.rejected(.unrecognized, status: 405))),
        row("413 M_UNKNOWN", response(413, body: #"{"errcode":"M_UNKNOWN"}"#), effect: .nonIdempotentWrite, expected: .failure(.rejected(.tooLarge, status: 413))),
        row("nginx HTML 413", response(413, headers: ["Content-Type": "text/html"], body: "<html><title>413 Request Entity Too Large</title></html>"), effect: .nonIdempotentWrite, expected: .failure(.rejected(.tooLarge, status: 413))),
        row("401 M_UNKNOWN with a token", response(401, body: #"{"errcode":"M_UNKNOWN"}"#), expected: .failure(.rejected(.unauthorized, status: 401))),
        row("400 M_UNKNOWN", response(400, body: #"{"errcode":"M_UNKNOWN"}"#), expected: .failure(.rejected(.unknown, status: 400))),
        row("409 M_UNKNOWN", response(409, body: #"{"errcode":"M_UNKNOWN"}"#), effect: .idempotentWrite, expected: .failure(.rejected(.unknown, status: 409))),
        row("400 M_NOT_FOUND", response(400, body: #"{"errcode":"M_NOT_FOUND"}"#), expected: .failure(.rejected(.notFound, status: 400))),
        row("404 M_FORBIDDEN", response(404, body: #"{"errcode":"M_FORBIDDEN"}"#), expected: .failure(.rejected(.forbidden, status: 404))),
        row("400 M_USER_LOCKED keeps its precedence", response(400, body: #"{"errcode":"M_USER_LOCKED"}"#), expected: .failure(.authentication(.accountRestricted(.locked, reason: nil)))),
        row("OAuth endpoint 404 M_UNKNOWN Matrix body", response(404, body: #"{"errcode":"M_UNKNOWN"}"#), authorization: .none, family: .oauthOther, expected: .failure(.rejected(.notFound, status: 404))),
        row("OAuth token endpoint 403 M_UNKNOWN Matrix body", response(403, body: #"{"errcode":"M_UNKNOWN"}"#), effect: .nonIdempotentWrite, authorization: .none, family: .oauthToken(.other), expected: .failure(.rejected(.forbidden, status: 403))),
    ]

    /// Answers from a server a cross-origin redirect withheld the token from (ES 1.3.3): a 401 or 403 is a plain
    /// rejection, never a rejected token, a restricted account or a UIA challenge; other statuses keep their rows.
    static let withheldCredentials: [ClassifierCase] = [
        row("withheld 401 without a body", response(401, credentials: .withheldOnRedirect), expected: .failure(.rejected(.noMatrixBody, status: 401))),
        row("withheld 401 HTML", response(401, headers: ["Content-Type": "text/html"], body: "<html>Unauthorized</html>", credentials: .withheldOnRedirect), expected: .failure(.rejected(.noMatrixBody, status: 401))),
        row("withheld 401 M_UNKNOWN_TOKEN", response(401, body: #"{"errcode":"M_UNKNOWN_TOKEN"}"#, credentials: .withheldOnRedirect), expected: .failure(.rejected(.unknownToken(.hard), status: 401))),
        row("withheld 401 M_MISSING_TOKEN", response(401, body: #"{"errcode":"M_MISSING_TOKEN"}"#, credentials: .withheldOnRedirect), expected: .failure(.rejected(.missingToken, status: 401))),
        row("withheld 401 with flows", response(401, body: #"{"flows":[{"stages":["m.login.password"]}],"session":"abc"}"#, credentials: .withheldOnRedirect), effect: .idempotentWrite, expected: .failure(.rejected(.noMatrixBody, status: 401))),
        row("withheld 403 M_USER_LOCKED", response(403, body: #"{"errcode":"M_USER_LOCKED"}"#, credentials: .withheldOnRedirect), expected: .failure(.rejected(.userLocked, status: 403))),
        row("withheld 403 M_UNKNOWN", response(403, body: #"{"errcode":"M_UNKNOWN"}"#, credentials: .withheldOnRedirect), expected: .failure(.rejected(.forbidden, status: 403))),
        row("withheld 404 bare", response(404, credentials: .withheldOnRedirect), expected: .failure(.rejected(.unrecognized, status: 404))),
        row("withheld 429", response(429, headers: ["Retry-After": "3"], credentials: .withheldOnRedirect), expected: .failure(.rateLimited(retryAfter: .seconds(3)))),
        row("withheld 200", response(200, body: "bytes", credentials: .withheldOnRedirect), expected: .success(status: 200)),
    ]

    /// OAuth token endpoint answers.
    static let oauth: [ClassifierCase] = [
        row("refresh grant invalid_grant", response(400, headers: ["Content-Type": "application/json"], body: #"{"error":"invalid_grant"}"#), effect: .nonIdempotentWrite, authorization: .none, family: .oauthToken(.refresh), expected: .failure(.authentication(.refreshRejected))),
        row("code grant invalid_grant", response(400, body: #"{"error":"invalid_grant"}"#), effect: .nonIdempotentWrite, authorization: .none, family: .oauthToken(.other), expected: .failure(.rejected(.oauth(.invalidGrant), status: 400))),
        row("token endpoint HTML 502 stays transient", response(502, headers: ["Content-Type": "text/html"], body: nginxPage), effect: .nonIdempotentWrite, authorization: .none, family: .oauthToken(.refresh), expected: .failure(.serverUnavailable(status: 502))),
        row("token endpoint reset after send", .transportError(.networkConnectionLost, .started), effect: .nonIdempotentWrite, authorization: .none, family: .oauthToken(.refresh), expected: .failure(.outcomeUnknown(.connectionLostAfterSend))),
    ]

    /// Success, UIA and unexpected statuses.
    static let others: [ClassifierCase] = [
        row("200", response(200, body: "{}"), expected: .success(status: 200)),
        row("401 with flows", response(401, body: #"{"flows":[{"stages":["m.login.password"]}],"session":"abc"}"#), effect: .idempotentWrite, expected: .failure(.interactiveAuthRequired(uiaChallenge))),
        row("unfollowed 302", response(302), expected: .protocolViolation),
    ]

    /// The challenge of the UIA row.
    static let uiaChallenge: UIAChallenge = {
        let document = try? JSONDocument.parse(Array(#"{"flows":[{"stages":["m.login.password"]}],"session":"abc"}"#.utf8))
        return document.flatMap { try? UIAChallenge(json: $0.root) } ?? UIAChallenge(session: nil, flows: [])
    }()
}

/// A verdict reduced to what the table compares.
enum Verdict: Sendable, Equatable {
    /// A success with its status.
    case success(status: Int)
    /// A failure.
    case failure(NetworkFailure)
    /// Any protocol violation.
    case protocolViolation

    /// The comparable form of `verdict`.
    init(_ verdict: Classified) {
        switch verdict {
        case .success(let response): self = .success(status: response.status)
        case .failure(.protocolViolation): self = .protocolViolation
        case .failure(let failure): self = .failure(failure)
        }
    }
}
