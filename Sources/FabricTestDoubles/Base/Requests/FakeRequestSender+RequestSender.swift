package import FabricAPI
import FabricCore
import FabricJSON
import Foundation

/// The conformance that `FakeRequestSender` names in its own documentation (PLAN W0.6 hand-off): now that
/// FabricAPI declares `RequestSender` and `Endpoint`, an endpoint is mapped to a `FakeRequest` (method, path
/// with query, body bytes) and the scripted answer back to a typed `Received` value, so code under test
/// that takes a `RequestSender` runs against a script. The classification of scripted HTTP errors follows
/// ES 1.3.4 in the cases the unit tests of other packages need; the real rules and their tests are
/// FabricNet's `FailureClassifier`.
extension FakeRequestSender: RequestSender {
    /// Records the request the endpoint renders and answers it from the script; a held request waits for the test's
    /// answer, and its cancellation is `NetworkFailure.cancelled`.
    package func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions)
        async throws(NetworkFailure) -> Received<E.Response>
    {
        let request = FakeRequest(Self.method(of: E.method), endpoint.target, body: Self.bytes(of: endpoint.body))
        let response: FakeResponse
        do throws(FakeRequestFailure) {
            response = try await send(request)
        } catch {
            switch error {
            case .unscripted: throw .localFault(.unclassifiedTransportOutcome)
            case .cancelled: throw .cancelled
            case .failed(let failureClass): throw Self.failure(for: failureClass)
            }
        }
        guard (200..<300).contains(response.status) else {
            throw Self.classify(status: response.status, body: response.body)
        }
        let value: E.Response
        do throws(ResponseDecodingError) {
            value = try E.decode(HTTPResponse(status: response.status, body: .memory([UInt8](response.body))))
        } catch {
            throw .protocolViolation(error)
        }
        return Received(
            value: value, receivedAt: time.continuousNow, serverDate: response.serverDate,
            trace: RequestTrace(id: options.trace, attempt: 1))
    }

    /// The same answer path; the script has no single flight, negative cache or retry of its own.
    package func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions)
        async throws(NetworkFailure) -> Received<E.Response>
    {
        try await send(endpoint, scope: scope, options: options.base)
    }

    /// The fake's method of an HTTP method.
    private static func method(of method: HTTPMethod) -> FakeMethod {
        switch method {
        case .get: .get
        case .put: .put
        case .post: .post
        case .delete: .delete
        }
    }

    /// The body bytes of a write; a streamed file is not read, so a script matches it by route alone.
    private static func bytes(of body: RequestBody) -> Data? {
        switch body {
        case .none, .file: nil
        case .json(let json): Data(json.bytes)
        case .form(let form): Data(form.bytes)
        }
    }

    /// The failure a scripted failure class stands for.
    private static func failure(for failureClass: FailureClass) -> NetworkFailure {
        switch failureClass {
        case .connectivity: .connectivity(.noPath)
        case .outcomeUnknown: .outcomeUnknown(.timedOutAfterSend)
        case .rateLimited(let retryAfter): .rateLimited(retryAfter: retryAfter)
        case .serverTransient: .serverUnavailable(status: 503)
        case .protocolViolation: .protocolViolation(.unreadable(offset: 0))
        case .credentialsRejected: .authentication(.tokenRejected(generation: .initial, softLogout: .hard))
        case .sessionEnded: .authentication(.notSignedIn)
        case .needsUser: .authentication(.accountRestricted(.locked, reason: nil))
        case .permanent: .rejected(.forbidden, status: 403)
        case .storageTransient, .storageFull, .ownershipLost, .storageFatal, .localFault:
            .localFault(.unclassifiedTransportOutcome)
        }
    }

    /// Classifies a scripted HTTP error answer: the status first, then the Matrix error body.
    private static func classify(status: Int, body: Data) -> NetworkFailure {
        let document = try? JSONDocument.parse([UInt8](body))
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
        case (_, _, .some(.userSuspended)): return .authentication(.accountRestricted(.suspended, reason: error?.message))
        case (_, _, .some(let kind)): return .rejected(kind, status: status)
        case (401, _, _): return .authentication(.tokenRejected(generation: .initial, softLogout: .hard))
        case (404, _, _), (405, _, _): return .rejected(.unrecognized, status: status)
        default: return .rejected(.noMatrixBody, status: status)
        }
    }
}
