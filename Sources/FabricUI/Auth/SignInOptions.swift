package import FabricAPI
package import FabricCore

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
    /// The OAuth authorisation server, when the homeserver delegates to one.
    package let oauth: OAuthOffer?
    /// Whether "Continue as Guest" is offered: the legacy registration API may be used and the server advertises v1.2 or
    /// later (EI 1.36). Discovery cannot tell whether the server registers guests, so a refusal ends as
    /// `methodNotOffered`.
    package let guest: Bool

    /// The methods `profile` offers.
    package init(_ profile: HomeserverProfile) {
        homeserver = profile.baseURL
        guest = profile.offersGuestAccounts
        switch profile.auth {
        case .oauth(let metadata, let legacy):
            oauth = OAuthOffer(metadata)
            let methods = LegacyMethods(legacy.flows)
            password = methods.password
            singleSignOn = methods.singleSignOn
        case .legacy(let flows):
            oauth = nil
            let methods = LegacyMethods(flows)
            password = methods.password
            singleSignOn = methods.singleSignOn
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
        password || !singleSignOn.isEmpty || oauth != nil
    }
}

/// The password and single sign-on methods of a legacy flow list.
nonisolated private struct LegacyMethods {
    /// Whether `m.login.password` is offered.
    let password: Bool
    /// The single sign-on choices.
    let singleSignOn: [SingleSignOnChoice]

    /// The methods of `flows`, none when there are no legacy flows.
    init(_ flows: LoginFlows?) {
        guard let flows else {
            password = false
            singleSignOn = []
            return
        }
        password = flows.flow(of: .password) != nil
        singleSignOn = flows.flow(of: .sso).map { flow in
            let named = (flow.identityProviders ?? []).map { SingleSignOnChoice.provider(id: $0.id, name: $0.name) }
            return named.isEmpty ? [.homeserverChoice] : named
        } ?? []
    }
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
