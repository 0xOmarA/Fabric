package import FabricAPI
import FabricCore
import FabricJSON
import Foundation
internal import os

/// The `RequestSender` implementation: one attempt is admission, credentials, the exchange,
/// classification and recording; reads that ask for it are retried under `RetryPolicy`.
extension RequestCoordinator: RequestSender {
    /// Sends one request once (side effects come only from intent steps, `/sync`, login and logout steps).
    package func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions)
        async throws(NetworkFailure) -> Received<E.Response>
    {
        let request = try PreparedRequest(endpoint, scope: scope, options: options, negativeKey: nil)
        return try await attempt(endpoint, request: request, attempt: 1)
    }

    /// Sends a read with single flight, negative caching and optional coordinator retries.
    package func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions)
        async throws(NetworkFailure) -> Received<E.Response>
    {
        let negativeKey: NegativeCacheKey? =
            switch options.negativeCaching {
            case .off: nil
            case .key(let key): key
            }
        let request = try PreparedRequest(endpoint, scope: scope, options: options.base, negativeKey: negativeKey)
        switch options.retry {
        case .callerOwned:
            return try await attempt(endpoint, request: request, attempt: 1)
        case .retryRead(let profile):
            return try await retrying(endpoint, request: request, profile: profile)
        case .waitOutRateLimits:
            return try await waitingOutRateLimits(endpoint, request: request)
        }
    }

    /// Sends `endpoint` again after each rate limit and returns its first other outcome. The 429 recorded the
    /// operation's pause, so the next attempt waits at admission for exactly the server's delay (at least the gate's
    /// minimum), never a hot loop.
    private func waitingOutRateLimits<E: ReadEndpoint>(_ endpoint: E, request: PreparedRequest)
        async throws(NetworkFailure) -> Received<E.Response>
    {
        var wireAttempt = 1
        while true {
            do {
                return try await attempt(endpoint, request: request, attempt: wireAttempt)
            } catch {
                guard case .rateLimited = error else {
                    throw error
                }
                wireAttempt += 1
            }
        }
    }

    /// One attempt of `endpoint`, decoded.
    func attempt<E: Endpoint>(_ endpoint: E, request: PreparedRequest, attempt: Int)
        async throws(NetworkFailure) -> Received<E.Response>
    {
        let answer = try await perform(request, attempt: attempt)
        let value: E.Response
        do {
            value = try await Self.decodeAnswer(E.self, answer.response)
        } catch {
            let failure = NetworkFailure.protocolViolation(error)
            switch (answer.duty, request.negativeKey) {
            case (.records, .some(let key)): negativeCache.record(.failed(failure), for: key, now: clock.now)
            case (.records, .none), (.logsOnly, _): break
            }
            throw failure
        }
        return Received(
            value: value, receivedAt: configuration.receipts.continuousNow, serverDate: Self.serverDate(of: answer.response),
            trace: answer.trace)
    }

    /// One attempt up to a success answer: admission, credentials (with the recovery of rejected tokens),
    /// the exchange (which passes the task's `RequestStartGate`), classification and recording.
    func perform(_ request: PreparedRequest, attempt: Int) async throws(NetworkFailure) -> SuccessAnswer {
        let counted = ForegroundRequests.counts(request.options.priority, of: request.rateClass)
        if counted {
            foreground.enter(request.scope)
        }
        defer {
            if counted {
                foreground.leave(request.scope)
            }
        }
        let origin = try await origin(of: request.scope)
        var credentialAttempt = CredentialAttempt.first
        while true {
            let breaker = try await admitCounting(request)
            let authorization = try await authorization(for: request)
            let wire = try await exchange(
                request, on: origin, authorization: authorization, attempt: attempt, breaker: breaker)
            let verdict = FailureClassifier.classify(
                wire.outcome,
                context: ClassificationContext(effect: request.effect, authorization: authorization.used, family: request.family))
            record(verdict, of: request, on: origin, wire: wire)
            if case .failure(.rejected) = verdict, case .response(let answer) = wire.outcome, let said = AnswerClassifier.refusalWords(of: answer.http) {
                ServerRefusalWords.record(said.words, code: said.code, for: wire.trace.id)
            }
            if case .failure(.rejected(.userLimitExceeded(let limit), _)) = verdict {
                // The limit's facts, kept with the refusal for the queued work that settles it (C-303).
                let info: String? = if case .page(let url) = limit.info { url.absoluteString } else { nil }
                ServerRefusalLimits.record(RefusalLimit(raisable: limit.upgrade == .raisable, info: info), for: wire.trace.id)
            }
            switch verdict {
            case .success(let response):
                if case .resentWithNewerToken = credentialAttempt, case .account(let account) = request.scope,
                    case .token(let generation) = authorization.used
                {
                    await configuration.credentials.resentTokenAccepted(account, generation: generation)
                }
                return SuccessAnswer(response: response, trace: wire.trace, duty: wire.duty)
            case .failure(.authentication(.tokenRejected(let generation, let softLogout))):
                guard case .account(let account) = request.scope else {
                    throw .authentication(.tokenRejected(generation: generation, softLogout: softLogout))
                }
                credentialAttempt = try await recover(
                    from: TokenRejection(account: account, generation: generation, softLogout: softLogout),
                    after: credentialAttempt)
            case .failure(let failure):
                throw failure
            }
        }
    }

    /// Admits `request`; a `/sync` counts as the app's own foreground work while it waits here, so a history fetch
    /// never sends a page while the live connection waits for a slot or a pause.
    private func admitCounting(_ request: PreparedRequest) async throws(NetworkFailure) -> BreakerClearance {
        guard request.rateClass == .sync else {
            return try await admit(request)
        }
        foreground.enter(request.scope)
        defer { foreground.leave(request.scope) }
        return try await admit(request)
    }

    /// Returns `true` once none of the app's own requests of `scope` is waiting or on the wire (every request of
    /// priority `visible` or `userInitiated`, and a `/sync` waiting at admission), `false` when the calling task is
    /// cancelled first. The history fetch calls it before each page (`docs/research/search-coverage.md` 2.2).
    package nonisolated func untilForegroundQuiet(_ scope: RequestScope) async -> Bool {
        await foreground.untilQuiet(scope)
    }

    /// The app's own requests of `scope` counted now (tests).
    package nonisolated func foregroundCount(of scope: RequestScope) -> Int {
        foreground.count(of: scope)
    }

    /// Logs the request and, when this caller holds its exchange's recording duty, applies the verdict to
    /// connectivity, breakers, the negative cache and pauses: once per wire exchange however many callers
    /// single flight joined to it (ES 1.3.5, C51).
    private func record(_ verdict: Classified, of request: PreparedRequest, on origin: RequestOrigin, wire: WireResult) {
        switch wire.duty {
        case .records: apply(verdict, of: request, on: origin, wire: wire)
        case .logsOnly: break
        }
        RequestLog.completed(request, verdict: verdict, wire: wire)
    }

    /// Updates connectivity, breakers, the negative cache and pauses from the verdict of one exchange.
    private func apply(_ verdict: Classified, of request: PreparedRequest, on origin: RequestOrigin, wire: WireResult) {
        let now = clock.now
        let failure: NetworkFailure? =
            switch verdict {
            case .success: nil
            case .failure(let failure): failure
            }
        if case .homeserver(let homeserver) = origin {
            recordConnectivity(wire.outcome, failure: failure, request: request, homeserver: homeserver)
        }
        if case .remoteServer(let server, let pass) = wire.breaker, let result = Self.remoteResult(of: failure) {
            breakers.record(RemoteServerOutcome(server: server, result: result, pass: pass))
            signal.notify()
        }
        if let key = request.negativeKey {
            switch failure {
            case .none: negativeCache.record(.succeeded, for: key, now: now)
            case .some(.cancelled): break
            case .some(let failure): negativeCache.record(.failed(failure), for: key, now: now)
            }
        }
        if case .rateLimited(let retryAfter) = failure {
            let record = pauses.pause(request.operation, of: request.scope, retryAfter: retryAfter, now: now)
            if record.novelty == .started {
                Signposts.emit(.netRateLimited)
                Log.network.notice(
                    "rate limited: \(request.operation.rawValue, privacy: .public) paused for \(now.duration(to: record.until), privacy: .public)"
                )
            }
        }
    }

    /// Feeds the connectivity model: answers from the homeserver prove reachability, connectivity failures
    /// count against it; everything else (storage, decoding, rejections, Fabric's own cancellations) is not
    /// evidence about the network (N2).
    private func recordConnectivity(
        _ outcome: TransportOutcome, failure: NetworkFailure?, request: PreparedRequest, homeserver: HomeserverURL
    ) {
        guard case .homeserver = request.target else {
            return
        }
        let changes: [ConnectivityChange] =
            switch (outcome, failure) {
            case (.response, _): connectivityModel.answered(by: homeserver)
            case (_, .some(.connectivity(.networkChanged))): []
            case (_, .some(.connectivity)): connectivityModel.connectivityFailed(at: homeserver)
            default: []
            }
        publish(changes)
    }

    /// Publishes connectivity changes and logs each at `notice`.
    func publish(_ changes: [ConnectivityChange]) {
        for change in changes {
            Log.network.notice("connectivity \(change.connectivity.name, privacy: .public)")
            connectivityUpdates.publish(change)
        }
    }

    /// The breaker result of a request that depended on a remote server; `nil` for outcomes that say nothing
    /// about the server (cancellation, rate limits, local faults).
    private static func remoteResult(of failure: NetworkFailure?) -> RemoteResult? {
        switch failure {
        case .none, .some(.rejected), .some(.authentication), .some(.interactiveAuthRequired), .some(.protocolViolation):
            .succeeded
        case .some(.connectivity(.networkChanged)), .some(.cancelled), .some(.rateLimited), .some(.localFault):
            nil
        case .some(.connectivity), .some(.serverUnavailable), .some(.outcomeUnknown):
            .failed
        }
    }

    /// Decodes a 2xx answer; bodies above 64 KiB are decoded off the coordinator.
    private static func decodeAnswer<E: Endpoint>(_ type: E.Type, _ response: TransportResponse)
        async throws(ResponseDecodingError) -> E.Response
    {
        switch response.body {
        case .memory(let bytes) where bytes.count <= inlineDecodeLimit:
            return try E.decode(response.http)
        case .memory, .source:
            return try await decodeConcurrently(type, response.http)
        }
    }

    /// Decodes on the global executor, so a large body never occupies the coordinator.
    @concurrent
    private static func decodeConcurrently<E: Endpoint>(_ type: E.Type, _ response: HTTPResponse)
        async throws(ResponseDecodingError) -> E.Response
    {
        try E.decode(response)
    }

    /// The largest body decoded inline.
    private static let inlineDecodeLimit = 64 * 1_024

    /// The homeserver's clock from the response's `Date` header (backbone 3.7), the latest date when a proxy added its
    /// own (`HTTPDate.serverDate(in:)`).
    static func serverDate(of response: TransportResponse) -> Knowledge<ServerInstant> {
        guard let instant = HTTPDate.serverDate(in: response.headers) else {
            return .unknown(.notReportedByServer)
        }
        return .known(instant)
    }
}

/// A 2xx answer with the trace of the exchange that produced it.
struct SuccessAnswer: Sendable {
    /// The answer.
    let response: TransportResponse
    /// The exchange's trace.
    let trace: RequestTrace
    /// Whether this caller records the exchange's effects, which a decoding failure of the body adds to.
    let duty: OutcomeDuty
}

/// Connectivity case names for logs.
extension Connectivity {
    /// The case name, logged `.public`.
    var name: String {
        switch self {
        case .online: "online"
        case .pathUnsatisfied: "pathUnsatisfied"
        case .serverUnreachable: "serverUnreachable"
        case .unknown: "unknown"
        }
    }
}
