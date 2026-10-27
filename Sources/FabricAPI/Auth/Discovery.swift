import FabricCore

/// The spec's discovery algorithm as a pure state machine (ES 1.4.3, spec "Server discovery"): it never
/// performs I/O. The sign-in executor (EI) makes the requests it names through `RequestSender` with
/// `RateClass.authentication` and `TimeoutProfile.discovery`, feeds every answer back, and acts on the final
/// `DiscoveryOutcome`; only the user's homeserver, its declared identity server and its declared
/// authorisation server are ever named (A9).
///
/// ```swift
/// var machine = DiscoveryMachine(input: .serverName(name))
/// var step = machine.start()
/// ```
package struct DiscoveryMachine: Sendable {
    /// Where the machine is.
    private var phase: Phase
    /// The input being resolved.
    private let input: DiscoveryInput

    /// A machine for `input`.
    package init(input: DiscoveryInput) {
        self.input = input
        phase = .idle
    }

    /// The first step: `.well-known` for names, `/versions` for a URL.
    package mutating func start() -> DiscoveryStep {
        switch input {
        case .url(let url):
            phase = .awaitingVersions(base: url, identity: .none)
            return .send([.versions(url)])
        case .userId(let user):
            return startWithServer(user.server)
        case .serverName(let server):
            return startWithServer(server)
        }
    }

    /// Feeds the answer to the request `request`.
    package mutating func receive(_ request: DiscoveryRequest, _ result: Result<DiscoveryResponse, NetworkFailure>) -> DiscoveryStep {
        switch phase {
        case .idle, .finished:
            return finish(.failed(.cancelled))
        case .awaitingWellKnown(let fallback):
            return receiveWellKnown(result, fallback: fallback)
        case .awaitingVersions(let base, let identity):
            return receiveVersions(result, base: base, identity: identity)
        case .awaitingSignIn(let base, let identity, let versions, let answers):
            return receiveSignIn(request, result, base: base, identity: identity, versions: versions, answers: answers)
        }
    }

    /// Ends discovery with `.cancelled`, for a user who closed the sheet.
    package mutating func cancel() -> DiscoveryStep {
        finish(.failed(.cancelled))
    }

    /// Asks for `.well-known` on the server name's hostname (spec: "Extract the hostname from the server name",
    /// then `GET https://hostname/.well-known/matrix/client`), falling back to `https://<server name>`, port
    /// included, when it gives no information: the spec leaves that default to the client, and a name that
    /// carries a port says where its server listens.
    private mutating func startWithServer(_ server: ServerName) -> DiscoveryStep {
        guard let wellKnown = try? HomeserverURL(validating: "https://\(server.hostname)"),
            let fallback = try? HomeserverURL(validating: "https://\(server.rawValue)")
        else {
            return finish(.failed(.baseURLInvalid))
        }
        phase = .awaitingWellKnown(fallback: fallback)
        return .send([.wellKnown(wellKnown)])
    }

    /// `.well-known`: a 404 (spec `IGNORE`) and a request that got no HTTP answer (ES 1.4.3) mean "no
    /// information"; any other non-200 answer and an unusable document ask the user (spec `FAIL_PROMPT`); a
    /// usable one names the base URL.
    private mutating func receiveWellKnown(_ result: Result<DiscoveryResponse, NetworkFailure>, fallback: HomeserverURL) -> DiscoveryStep {
        switch result {
        case .success(.wellKnown(let document)):
            return adopt(document, fallback: fallback)
        case .success:
            return finish(.failed(.wellKnownInvalid))
        case .failure(let failure):
            switch failure {
            case .cancelled:
                return finish(.failed(.cancelled))
            case .protocolViolation:
                return finish(.prompt(.wellKnownInvalid))
            case .rejected(_, status: 404), .connectivity, .outcomeUnknown:
                phase = .awaitingVersions(base: fallback, identity: .none)
                return .send([.versions(fallback)])
            case .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected, .localFault:
                return finish(.prompt(.wellKnownUnavailable(failure)))
            }
        }
    }

    /// Validates `base_url` and the identity server of a `.well-known` document.
    private mutating func adopt(_ document: ClientWellKnown, fallback: HomeserverURL) -> DiscoveryStep {
        let base: HomeserverURL
        do {
            base = try HomeserverURL(validating: document.homeserverBaseURL)
        } catch {
            switch error {
            case .insecurePublicHost: return finish(.failed(.insecurePublicHost))
            case .malformed, .unsupportedScheme: return finish(.failed(.baseURLInvalid))
            }
        }
        let identity: IdentityServerChoice =
            document.identityServerBaseURL.flatMap { try? HomeserverURL(validating: $0) }.map(IdentityServerChoice.declared) ?? .none
        phase = .awaitingVersions(base: base, identity: identity)
        return .send([.versions(base)])
    }

    /// `/versions`: failure or no `v1.x` ends discovery; success probes the sign-in methods in parallel.
    private mutating func receiveVersions(
        _ result: Result<DiscoveryResponse, NetworkFailure>, base: HomeserverURL, identity: IdentityServerChoice
    ) -> DiscoveryStep {
        switch result {
        case .success(.versions(let versions)):
            guard versions.advertisesSupportedVersion else {
                return finish(.failed(.unsupportedVersions(versions)))
            }
            phase = .awaitingSignIn(base: base, identity: identity, versions: versions, answers: SignInAnswers())
            return .send([.authMetadata(base), .loginFlows(base)])
        case .success:
            return finish(.failed(.versionsUnreachable(.localFault(.unclassifiedTransportOutcome))))
        case .failure(.cancelled):
            return finish(.failed(.cancelled))
        case .failure(let failure):
            return finish(.failed(.versionsUnreachable(failure)))
        }
    }

    /// `/auth_metadata` and `/login`: both answers decide the sign-in methods.
    private mutating func receiveSignIn(
        _ request: DiscoveryRequest, _ result: Result<DiscoveryResponse, NetworkFailure>, base: HomeserverURL,
        identity: IdentityServerChoice, versions: SupportedVersions, answers: SignInAnswers
    ) -> DiscoveryStep {
        if case .failure(.cancelled) = result {
            return finish(.failed(.cancelled))
        }
        var answers = answers
        switch request {
        case .authMetadata: answers.authMetadata = .answered(result)
        case .loginFlows: answers.loginFlows = .answered(result)
        case .wellKnown, .versions: break
        }
        guard case .answered(let authResult) = answers.authMetadata, case .answered(let loginResult) = answers.loginFlows else {
            phase = .awaitingSignIn(base: base, identity: identity, versions: versions, answers: answers)
            return .waiting
        }
        return conclude(base: base, identity: identity, versions: versions, auth: authResult, login: loginResult)
    }

    /// Combines the two probe answers into the profile or the specific problem.
    private mutating func conclude(
        base: HomeserverURL, identity: IdentityServerChoice, versions: SupportedVersions,
        auth: Result<DiscoveryResponse, NetworkFailure>, login: Result<DiscoveryResponse, NetworkFailure>
    ) -> DiscoveryStep {
        let metadata: Probe<AuthServerMetadata>
        switch auth {
        case .success(.authMetadata(let value)): metadata = .present(value)
        case .success: metadata = .failed(.localFault(.unclassifiedTransportOutcome))
        case .failure(let failure): metadata = Self.probe(failure)
        }
        let flows: Probe<LoginFlows>
        switch login {
        case .success(.loginFlows(let value)): flows = .present(value)
        case .success: flows = .failed(.localFault(.unclassifiedTransportOutcome))
        case .failure(let failure): flows = Self.probe(failure)
        }
        switch (metadata, flows) {
        case (.present(let metadata), .present(let flows)):
            return ready(base, identity, versions, .oauth(metadata, legacy: flows.flows.isEmpty ? .none : .flows(flows)))
        case (.present(let metadata), .absent), (.present(let metadata), .failed):
            return ready(base, identity, versions, .oauth(metadata, legacy: .none))
        case (.absent, .present(let flows)):
            return flows.flows.isEmpty ? finish(.failed(.noSignInMethods)) : ready(base, identity, versions, .legacy(flows))
        case (.absent, .absent):
            return finish(.failed(.noSignInMethods))
        case (.failed(let failure), _), (_, .failed(let failure)):
            return finish(.failed(.signInMethodsUnreachable(failure)))
        }
    }

    /// A 404 or `M_UNRECOGNIZED` means the API is not offered; any other failure is a real failure.
    private static func probe<Value>(_ failure: NetworkFailure) -> Probe<Value> {
        switch failure {
        case .rejected(.unrecognized, _), .rejected(.notFound, _), .rejected(.noMatrixBody, _): .absent
        case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired,
            .rejected, .protocolViolation, .cancelled, .localFault:
            .failed(failure)
        }
    }

    /// Finishes with a ready profile.
    private mutating func ready(
        _ base: HomeserverURL, _ identity: IdentityServerChoice, _ versions: SupportedVersions, _ auth: AuthenticationOptions
    ) -> DiscoveryStep {
        finish(.ready(HomeserverProfile(baseURL: base, identityServer: identity, versions: versions, auth: auth)))
    }

    /// Ends the machine with `outcome`.
    private mutating func finish(_ outcome: DiscoveryOutcome) -> DiscoveryStep {
        phase = .finished
        return .finished(outcome)
    }

    /// Where the machine is.
    private enum Phase: Sendable {
        /// Not started.
        case idle
        /// Waiting for `.well-known` (asked of `https://<hostname>`); `fallback` is `https://<server name>`, port
        /// included.
        case awaitingWellKnown(fallback: HomeserverURL)
        /// Waiting for `/versions` of `base`.
        case awaitingVersions(base: HomeserverURL, identity: IdentityServerChoice)
        /// Waiting for the two sign-in probes.
        case awaitingSignIn(base: HomeserverURL, identity: IdentityServerChoice, versions: SupportedVersions, answers: SignInAnswers)
        /// Over.
        case finished
    }

    /// What one sign-in probe came to.
    private enum Probe<Value: Sendable>: Sendable {
        /// The API answered.
        case present(Value)
        /// The API is not offered.
        case absent
        /// The probe failed for another reason.
        case failed(NetworkFailure)
    }

    /// The answers of the two parallel probes so far.
    private struct SignInAnswers: Sendable {
        /// The answer to `/auth_metadata`.
        var authMetadata: Answer = .pending
        /// The answer to `/login`.
        var loginFlows: Answer = .pending
    }

    /// One probe's answer, or none yet.
    private enum Answer: Sendable {
        /// Not answered.
        case pending
        /// Answered with this result.
        case answered(Result<DiscoveryResponse, NetworkFailure>)
    }
}
