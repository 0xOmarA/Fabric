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
    /// `.well-known` answered with a status other than 200 and 404 (5xx, 429, 403, 401 and the like): the spec's
    /// `FAIL_PROMPT`, since only a 404 means the server publishes nothing. Carries the classified failure.
    case wellKnownUnavailable(NetworkFailure)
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
    /// `.well-known` declares an identity server whose `base_url` is not an absolute `https` URL (discovery step 6
    /// validates it "as in the step above": not a URL is `FAIL_ERROR`; identity-service-api.md:37-39 requires HTTPS).
    case identityServerInvalid
    /// `.well-known` names a homeserver whose `base_url` is a URL, and declares `m.identity_server` without a
    /// `base_url` (discovery step 6's `FAIL_PROMPT`). Carries that homeserver, which a user who confirms continues
    /// with, and with no identity server.
    case identityServerBaseURLMissing(homeserver: HomeserverURL)
    /// The declared identity server's status check (`GET /_matrix/identity/v2`) failed or did not answer an object
    /// (discovery step 6: a failed validation is `FAIL_ERROR`); carries the classified failure.
    case identityServerUnreachable(NetworkFailure)
    /// The user cancelled.
    case cancelled
}

/// Everything sign-in needs, persisted at login so later starts need no network (C58).
package struct HomeserverProfile: Sendable, Equatable {
    /// Base URL.
    package let baseURL: HomeserverURL
    /// The identity server `.well-known` declared and discovery validated, the default until `m.identity_server`
    /// account data names another or none (client-server-api `m.identity_server`, EI 1.37).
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
    /// Declared by `.well-known` with an `https` base URL whose status check answered (discovery step 6).
    case declared(IdentityServerURL)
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
    /// `GET https://<hostname>/.well-known/matrix/client`, the server name without its port.
    case wellKnown(HomeserverURL)
    /// `GET <base>/_matrix/client/versions`.
    case versions(HomeserverURL)
    /// `GET <base>/_matrix/client/v1/auth_metadata`.
    case authMetadata(HomeserverURL)
    /// `GET <base>/_matrix/client/v3/login`.
    case loginFlows(HomeserverURL)
    /// `GET <identity server>/_matrix/identity/v2`, the status check of a declared identity server (`pingV2`), sent in
    /// parallel with `/versions`.
    case identityStatus(IdentityServerURL)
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
    /// The identity server's status check answered with an object.
    case identityStatus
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
