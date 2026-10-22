package import FabricAPI
package import FabricCore
internal import FabricJSON

/// The sign-in methods a homeserver offers, worked out once from its discovery profile (ES 1.4.3), so the sheet
/// shows exactly the buttons that can work and a legacy-only server never shows an OAuth button.
///
/// ```swift
/// let options = SignInOptions(profile)
/// if options.password { showPasswordFields() }
/// ```
nonisolated package struct SignInOptions: Sendable, Equatable {
    /// The homeserver the methods belong to.
    package let homeserver: HomeserverURL
    /// Whether the server takes a user name and password (`m.login.password`).
    package let password: Bool
    /// The single sign-on choices of `m.login.sso`, in server order; empty when it is not offered.
    package let singleSignOn: [SingleSignOnChoice]
    /// Whether the server takes a code generated on another signed-in device: its `m.login.token` flow says
    /// `get_login_token: true` (`login.yaml`, `login_token.yaml`), so a client that is not signed in can tell the server
    /// supports `POST /login/get_token`, and no flow carries `oauth_aware_preferred: true`, since an OAuth 2.0 aware
    /// client then takes only the OAuth path (v1.18, EI S14); without it no code is ever sent.
    package let acceptsSignInCode: Bool
    /// The OAuth authorisation server, when the homeserver delegates to one.
    package let oauth: OAuthOffer?

    /// The methods `profile` offers.
    package init(_ profile: HomeserverProfile) {
        homeserver = profile.baseURL
        switch profile.auth {
        case .oauth(let metadata, let legacy):
            oauth = OAuthOffer(metadata)
            let methods = LegacyMethods(legacy.flows)
            password = methods.password
            singleSignOn = methods.singleSignOn
            acceptsSignInCode = methods.signInCode
        case .legacy(let flows):
            oauth = nil
            let methods = LegacyMethods(flows)
            password = methods.password
            singleSignOn = methods.singleSignOn
            acceptsSignInCode = methods.signInCode
        }
    }

    /// Whether the connection to the homeserver is plain `http` on the local network, which the sheet warns about.
    package var warnsAboutInsecureConnection: Bool {
        switch homeserver {
        case .secure: false
        case .insecureLocal: true
        }
    }

    /// Whether any way to sign in remains.
    package var offersAnything: Bool {
        password || !singleSignOn.isEmpty || oauth != nil || acceptsSignInCode
    }
}

/// The password, single sign-on and sign-in code methods of a legacy flow list.
nonisolated private struct LegacyMethods {
    /// Whether `m.login.password` is offered.
    let password: Bool
    /// The single sign-on choices.
    let singleSignOn: [SingleSignOnChoice]
    /// Whether `m.login.token` is offered with `get_login_token: true` and no flow prefers OAuth.
    let signInCode: Bool

    /// The methods of `flows`, none when there are no legacy flows.
    init(_ flows: LoginFlows?) {
        guard let flows else {
            password = false
            singleSignOn = []
            signInCode = false
            return
        }
        password = flows.flow(of: .password) != nil
        let prefersOAuth = flows.flows.contains { $0.extensions[Self.oauthAwarePreferred] == .bool(true) }
        signInCode = flows.flow(of: .token)?.getLoginToken == true && !prefersOAuth
        singleSignOn = flows.flow(of: .sso).map { flow in
            let named = (flow.identityProviders ?? []).map { SingleSignOnChoice.provider(id: $0.id, name: $0.name) }
            return named.isEmpty ? [.homeserverChoice] : named
        } ?? []
    }

    /// `oauth_aware_preferred` (v1.18), which the flow types decode as an extension member.
    private static let oauthAwarePreferred: JSONKey = "oauth_aware_preferred"
}

/// The legacy flows of a legacy-with-OAuth profile, absent when the server offers none.
extension LegacyFlowsAvailability {
    /// The flows, or `nil` for a server with OAuth only.
    fileprivate nonisolated var flows: LoginFlows? {
        switch self {
        case .none: nil
        case .flows(let flows): flows
        }
    }
}

/// One way to sign in through the homeserver's single sign-on.
nonisolated package enum SingleSignOnChoice: Sendable, Equatable {
    /// The server shows its own provider page.
    case homeserverChoice
    /// A provider the server listed, by its opaque ID.
    case provider(id: String, name: UserText)

    /// The provider the sign-in flow is asked for.
    package var provider: SSOProvider {
        switch self {
        case .homeserverChoice: .homeserverChoice
        case .provider(let id, _): .identityProvider(id)
        }
    }
}

/// What the OAuth authorisation server supports.
nonisolated package struct OAuthOffer: Sendable, Equatable {
    /// The server's metadata, passed to the sign-in flows.
    package let metadata: AuthServerMetadata
    /// Whether `prompt=create` is supported, so the sheet can offer account creation.
    package let createsAccounts: Bool
    /// Whether the device authorisation grant is supported, for "Sign in with another device".
    package let signsInWithAnotherDevice: Bool

    /// The offer `metadata` makes.
    package init(_ metadata: AuthServerMetadata) {
        self.metadata = metadata
        createsAccounts = metadata.promptValuesSupported?.contains("create") ?? false
        signsInWithAnotherDevice = metadata.deviceAuthorizationEndpoint != nil
    }
}
