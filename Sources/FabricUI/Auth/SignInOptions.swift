package import FabricAPI
package import FabricAccount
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
    /// "Forgot Password?" (decision 15's gating fact, DESIGN 3.22): what the reset probe found. A page without the
    /// password method has none (an OAuth-only server resets at its authorisation server), and is never probed; a
    /// page with it waits for the probe (`checking`) until `SignInModel` applies the answer.
    package let passwordReset: PasswordResetAvailability
    /// The hosts a reset code may be submitted to, for the offer the probe's answer makes.
    private let resetHosts: ValidationHosts

    /// The methods `profile` offers.
    package init(_ profile: HomeserverProfile) {
        homeserver = profile.baseURL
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
        passwordReset = password ? .checking : .notOffered
        resetHosts = ValidationHosts(profile)
    }

    /// The same methods with the reset as `availability` says.
    private init(_ options: SignInOptions, passwordReset availability: PasswordResetAvailability) {
        homeserver = options.homeserver
        password = options.password
        singleSignOn = options.singleSignOn
        oauth = options.oauth
        resetHosts = options.resetHosts
        passwordReset = availability
    }

    /// Whether the methods page sends the reset probe: it shows the password method, whose password the reset
    /// changes (DESIGN 3.22).
    package var probesPasswordReset: Bool {
        password
    }

    /// The same methods once the probe answered `answer` definitively, or with a temporary answer after which the
    /// probe `gaveUp` (three retries) or is retried. A page without the password method keeps no link.
    package func applying(_ answer: ResetProbeAnswer, gaveUp: Bool) -> SignInOptions {
        guard probesPasswordReset else {
            return self
        }
        let availability: PasswordResetAvailability =
            switch answer {
            case .offered(let media): .offered(PasswordResetOffer(hosts: resetHosts, media: media))
            case .notOffered: .notOffered
            case .temporary: gaveUp ? .didNotAnswer : .checking
            }
        return SignInOptions(self, passwordReset: availability)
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

/// Whether the methods page draws "Forgot Password?" (DESIGN 3.22, decision 15).
nonisolated package enum PasswordResetAvailability: Sendable, Equatable {
    /// No link: the page has no password method, or the probe's definitive answer found no reset.
    case notOffered
    /// The probe has no definitive answer yet: the link is drawn disabled with "Checking with example.org…" while
    /// the probe is retried.
    case checking
    /// Three retries met temporary answers: the link stays disabled with "example.org didn't answer. Go back and
    /// continue to try again."; the next look-up of the server probes again.
    case didNotAnswer
    /// The link is drawn and enabled.
    case offered(PasswordResetOffer)

    /// The offer, when the link is enabled.
    package var offer: PasswordResetOffer? {
        if case .offered(let offer) = self {
            return offer
        }
        return nil
    }
}

/// The signed-out password reset a server offers.
nonisolated package struct PasswordResetOffer: Sendable, Equatable {
    /// The hosts a reset code may be submitted to: the homeserver, its declared identity server and its
    /// authorisation server.
    package let hosts: ValidationHosts
    /// The media the server resets by, which the reset page's field follows.
    package let media: ResetMedia

    /// An offer by `media` whose codes may go to `hosts`.
    package init(hosts: ValidationHosts, media: ResetMedia) {
        self.hosts = hosts
        self.media = media
    }
}
