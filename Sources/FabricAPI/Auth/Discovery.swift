import FabricCore

/// The spec's discovery algorithm as a pure state machine (ES 1.4.3, spec "Server discovery"): it never
/// performs I/O. The sign-in executor (EI) uses `RequestSender` with `TimeoutProfile.discovery`. The public
/// login methods use the fetch pool so both sign-in reads can start together. It feeds each answer back and acts on the final
/// `DiscoveryOutcome`; only the user's homeserver, its declared identity server and its declared
/// authorisation server are ever named (A9). A declared identity server is validated like the homeserver (spec
/// discovery step 6): an `https` base URL (identity-service-api.md:37-39) whose status check `GET /_matrix/identity/v2`
/// answers an object, asked in parallel with `/versions`; either failure is `FAIL_ERROR`.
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
            phase = .awaitingVersions(base: url, identity: .none, answers: VersionAnswers(identityStatus: .notAsked))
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
        case .awaitingVersions(let base, let identity, let answers):
            return receiveVersions(request, result, base: base, identity: identity, answers: answers)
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
                phase = .awaitingVersions(base: fallback, identity: .none, answers: VersionAnswers(identityStatus: .notAsked))
                return .send([.versions(fallback)])
            case .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected, .localFault:
                return finish(.prompt(.wellKnownUnavailable(failure)))
            }
        }
    }

    /// Validates `base_url` and the identity server of a `.well-known` document: an `m.identity_server` without
    /// `base_url` asks the user, naming the homeserver to go on with (step 6's `FAIL_PROMPT`); a declared identity
    /// server whose `base_url` is not an `https` URL ends discovery (`FAIL_ERROR`); a valid one is checked in parallel
    /// with `/versions`.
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
        if document.identityServerLacksBaseURL {
            return finish(.prompt(.identityServerBaseURLMissing(homeserver: base)))
        }
        guard let declared = document.identityServerBaseURL else {
            phase = .awaitingVersions(base: base, identity: .none, answers: VersionAnswers(identityStatus: .notAsked))
            return .send([.versions(base)])
        }
        let server: IdentityServerURL
        do {
            server = try IdentityServerURL(validating: declared)
        } catch {
            return finish(.failed(.identityServerInvalid))
        }
        phase = .awaitingVersions(base: base, identity: .declared(server), answers: VersionAnswers(identityStatus: .pending))
        return .send([.versions(base), .identityStatus(server)])
    }

    /// `/versions` and, when an identity server is declared, its status check: once both answered, a `/versions`
    /// failure or no `v1.x` ends discovery first, then a failed status check; otherwise the sign-in methods are probed
    /// in parallel.
    private mutating func receiveVersions(
        _ request: DiscoveryRequest, _ result: Result<DiscoveryResponse, NetworkFailure>, base: HomeserverURL,
        identity: IdentityServerChoice, answers: VersionAnswers
    ) -> DiscoveryStep {
        if case .failure(.cancelled) = result {
            return finish(.failed(.cancelled))
        }
        var answers = answers
        switch request {
        case .versions: answers.versions = .answered(result)
        case .identityStatus: answers.identityStatus = .answered(result)
        case .wellKnown, .authMetadata, .loginFlows: break
        }
        guard case .answered(let versionsResult) = answers.versions, !answers.identityStatus.isPending else {
            phase = .awaitingVersions(base: base, identity: identity, answers: answers)
            return .waiting
        }
        let versions: SupportedVersions
        switch versionsResult {
        case .success(.versions(let value)):
            guard value.advertisesSupportedVersion else {
                return finish(.failed(.unsupportedVersions(value)))
            }
            versions = value
        case .success:
            return finish(.failed(.versionsUnreachable(.localFault(.unclassifiedTransportOutcome))))
        case .failure(let failure):
            return finish(.failed(.versionsUnreachable(failure)))
        }
        if case .answered(let status) = answers.identityStatus {
            switch status {
            case .success(.identityStatus): break
            case .success: return finish(.failed(.identityServerUnreachable(.localFault(.unclassifiedTransportOutcome))))
            case .failure(let failure): return finish(.failed(.identityServerUnreachable(failure)))
            }
        }
        phase = .awaitingSignIn(base: base, identity: identity, versions: versions, answers: SignInAnswers())
        return .send([.authMetadata(base), .loginFlows(base)])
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
        case .wellKnown, .versions, .identityStatus: break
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
        /// Waiting for `/versions` of `base` and the declared identity server's status check.
        case awaitingVersions(base: HomeserverURL, identity: IdentityServerChoice, answers: VersionAnswers)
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

    /// The answers of `/versions` and the identity server's status check so far.
    private struct VersionAnswers: Sendable {
        /// The answer to `/versions`.
        var versions: Answer = .pending
        /// The status check of the declared identity server.
        var identityStatus: IdentityStatusAnswer
    }

    /// The identity server's status check.
    private enum IdentityStatusAnswer: Sendable {
        /// No identity server is declared, so nothing is asked.
        case notAsked
        /// Asked, not answered.
        case pending
        /// Answered with this result.
        case answered(Result<DiscoveryResponse, NetworkFailure>)

        /// Whether the check is still outstanding.
        var isPending: Bool {
            switch self {
            case .pending: true
            case .notAsked, .answered: false
            }
        }
    }

    /// One probe's answer, or none yet.
    private enum Answer: Sendable {
        /// Not answered.
        case pending
        /// Answered with this result.
        case answered(Result<DiscoveryResponse, NetworkFailure>)
    }
}
