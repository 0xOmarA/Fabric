package import FabricCore

/// What the user typed on the sign-in screen.
package enum DiscoveryInput: Sendable, Hashable {
    /// `@user:server`; discovery starts from the server name.
    case userId(UserId)
    /// A bare server name.
    case serverName(ServerName)
    /// A homeserver URL entered directly (skips `.well-known`).
    case url(HomeserverURL)
}

/// The spec's discovery outcomes (`FAIL_PROMPT`, `FAIL_ERROR`) plus success.
package enum DiscoveryOutcome: Sendable, Equatable {
    /// Ready to offer sign-in methods.
    case ready(HomeserverProfile)
    /// Discovery data was unusable; the user may confirm or correct the URL.
    case prompt(DiscoveryProblem)
    /// The server is not a usable homeserver.
    case failed(DiscoveryProblem)
}

/// Specific discovery problems; each maps to its own message (A9).
package enum DiscoveryProblem: Sendable, Equatable {
    /// `.well-known` was not JSON or lacked `m.homeserver`.
    case wellKnownInvalid
    /// `base_url` was not an absolute http(s) URL.
    case baseURLInvalid
    /// `/versions` failed with this classified failure.
    case versionsUnreachable(NetworkFailure)
    /// `/versions` answered but advertises no `v1.x` version (Fabric speaks v1.1 to v1.19; media endpoints
    /// follow `MediaEndpointGeneration`).
    case unsupportedVersions(SupportedVersions)
    /// The sign-in probes (`/auth_metadata`, `/login`) failed with this classified failure.
    case signInMethodsUnreachable(NetworkFailure)
    /// Neither OAuth nor legacy sign-in is offered.
    case noSignInMethods
    /// Plain http to a public host.
    case insecurePublicHost
    /// The user cancelled.
    case cancelled
}

/// Everything sign-in needs, persisted at login so later starts need no network (C58).
package struct HomeserverProfile: Sendable, Equatable {
    /// Base URL.
    package let baseURL: HomeserverURL
    /// Identity server from `.well-known`, when present.
    package let identityServer: IdentityServerChoice
    /// `/versions` result.
    package let versions: SupportedVersions
    /// Sign-in methods.
    package let auth: AuthenticationOptions

    /// A profile.
    package init(baseURL: HomeserverURL, identityServer: IdentityServerChoice, versions: SupportedVersions, auth: AuthenticationOptions) {
        self.baseURL = baseURL
        self.identityServer = identityServer
        self.versions = versions
        self.auth = auth
    }
}

/// Whether discovery found an identity server.
package enum IdentityServerChoice: Sendable, Hashable {
    /// None declared.
    case none
    /// Declared and validated.
    case declared(HomeserverURL)
}

/// How the server lets clients sign in.
package enum AuthenticationOptions: Sendable, Hashable {
    /// OAuth 2.0 (`/auth_metadata` answered); legacy flows when `/login` also answered.
    case oauth(AuthServerMetadata, legacy: LegacyFlowsAvailability)
    /// Legacy `/login` flows only (`/auth_metadata` answered 404 or `M_UNRECOGNIZED`).
    case legacy(LoginFlows)
}

/// Whether legacy flows exist alongside OAuth.
package enum LegacyFlowsAvailability: Sendable, Hashable {
    /// `/login` offered no flows or 404.
    case none
    /// These flows.
    case flows(LoginFlows)
}

/// A request the discovery machine asks its executor to make.
package enum DiscoveryRequest: Sendable, Hashable {
    /// `GET https://<server>/.well-known/matrix/client`.
    case wellKnown(HomeserverURL)
    /// `GET <base>/_matrix/client/versions`.
    case versions(HomeserverURL)
    /// `GET <base>/_matrix/client/v1/auth_metadata`.
    case authMetadata(HomeserverURL)
    /// `GET <base>/_matrix/client/v3/login`.
    case loginFlows(HomeserverURL)
}

/// The decoded answer to one discovery request.
package enum DiscoveryResponse: Sendable, Equatable {
    /// The `.well-known` document.
    case wellKnown(ClientWellKnown)
    /// The `/versions` body.
    case versions(SupportedVersions)
    /// The authorisation server metadata.
    case authMetadata(AuthServerMetadata)
    /// The legacy login flows.
    case loginFlows(LoginFlows)
}

/// What the machine wants next.
package enum DiscoveryStep: Sendable, Equatable {
    /// Make these requests (in parallel when there are several) and feed each answer back.
    case send([DiscoveryRequest])
    /// Nothing new to send: another request is still outstanding.
    case waiting
    /// Discovery is over.
    case finished(DiscoveryOutcome)
}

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

    /// Asks for the server's `.well-known`, falling back to `https://<server>` when it gives no information.
    private mutating func startWithServer(_ server: ServerName) -> DiscoveryStep {
        guard let base = try? HomeserverURL(validating: "https://\(server.rawValue)") else {
            return finish(.failed(.baseURLInvalid))
        }
        phase = .awaitingWellKnown(fallback: base)
        return .send([.wellKnown(base)])
    }

    /// `.well-known`: 404 and connection failures mean "no information"; an unusable document asks the
    /// user; a usable one names the base URL.
    private mutating func receiveWellKnown(_ result: Result<DiscoveryResponse, NetworkFailure>, fallback: HomeserverURL) -> DiscoveryStep {
        switch result {
        case .success(.wellKnown(let document)):
            return adopt(document, fallback: fallback)
        case .success:
            return finish(.failed(.wellKnownInvalid))
        case .failure(.cancelled):
            return finish(.failed(.cancelled))
        case .failure(.protocolViolation):
            return finish(.prompt(.wellKnownInvalid))
        case .failure(.connectivity), .failure(.outcomeUnknown), .failure(.rateLimited), .failure(.serverUnavailable),
            .failure(.authentication), .failure(.interactiveAuthRequired), .failure(.rejected), .failure(.localFault):
            phase = .awaitingVersions(base: fallback, identity: .none)
            return .send([.versions(fallback)])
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
        /// Waiting for `.well-known`; `fallback` is `https://<server>`.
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
