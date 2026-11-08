package import FabricAPI
package import FabricAccount
package import FabricCore
package import FabricMedia

/// The sign-in methods a homeserver offers, worked out once from its discovery profile (ES 1.4.3), so the sheet
/// shows exactly the buttons that can work and a legacy-only server never shows an OAuth button.
///
/// Fabric is an OAuth 2.0 aware client (spec v1.18, "OAuth 2.0 aware clients"; EI S14): where the server's
/// `m.login.sso` flow sets `oauth_aware_preferred: true` (Matrix Authentication Service in compatibility mode, as on
/// matrix.org) only that path is offered: the OAuth API when the server publishes its metadata, otherwise the legacy
/// single sign-on, and never the password form, `POST /register` or a guest. A server with both APIs and no such flag
/// offers the methods of both, since the spec lets a client use either; it gets one way to create an account, the
/// authorisation server's sign-up page when it has one, so the sheet never shows two (CR-W12-45).
///
/// ```swift
/// let options = SignInOptions(profile)
/// if options.password { showPasswordFields() }
/// ```
nonisolated package struct SignInOptions: Sendable, Equatable {
    /// The homeserver the methods belong to.
    package let homeserver: HomeserverURL
    /// Whether the server takes a user name and password (`m.login.password`) and does not prefer OAuth.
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
    /// Whether the server's `m.login.sso` flow carries `oauth_aware_preferred: true` (v1.18, "OAuth 2.0 aware clients"):
    /// the setup window then offers that one flow as one prominent method button and nothing else but Create Account…
    /// and, with the device grant, Sign In with Another Device… (DESIGN 3.22.5).
    package let prefersOAuth: Bool
    /// How the sheet offers to create an account; absent when it offers no way.
    package let accountCreation: AccountCreationRoute?
    /// Whether "Continue as Guest" is offered: the legacy registration API may be used and the server advertises v1.2 or
    /// later (EI 1.36). Discovery cannot tell whether the server registers guests, so a refusal ends as
    /// `methodNotOffered`.
    package let guest: Bool
    /// "Forgot Password?" (decision 15's gating fact, DESIGN 3.22): what the reset probe found. A page without the
    /// password method has none (an OAuth-only server resets at its authorisation server), and is never probed; a
    /// page with it waits for the probe (`checking`) until `SignInModel` applies the answer.
    package private(set) var passwordReset: PasswordResetAvailability
    /// Create Account… through the legacy form (DESIGN 3.22.5, route 3): what the registration probe found. Only a page
    /// whose way to create an account is the legacy form (`accountCreation == .legacyRegistration`: no OAuth `create`,
    /// no flow with `oauth_aware_preferred`, the password method listed) is probed; every other page has
    /// `.notOffered` here, and its route, if any, is `accountCreation`'s.
    package private(set) var registration: RegistrationAvailability
    /// The hosts a validation code may go to (EI 1.34): the homeserver, the identity server its `.well-known`
    /// declares and its authorisation server. The reset offer the probe's answer makes and the registration form's
    /// phone stage both submit codes only to these.
    package let validationHosts: ValidationHosts
    /// The `icon` of each identity provider that names one, by provider ID (`sso_login_flow.yaml`). The `brand` is
    /// never kept: Fabric ships no brand artwork and draws no logo from it (owner decision 16, answer 1).
    private let icons: [String: MxcUri]
    /// What each icon's fetch gave so far.
    private var pictures: [MxcUri: ProviderPicture]

    /// The methods `profile` offers.
    package init(_ profile: HomeserverProfile) {
        homeserver = profile.baseURL
        guest = profile.offersGuestAccounts
        let methods: LegacyMethods
        let flows: LoginFlows?
        switch profile.auth {
        case .oauth(let metadata, let legacy):
            oauth = OAuthOffer(metadata)
            methods = LegacyMethods(beside: legacy.flows)
            flows = legacy.flows
        case .legacy(let legacyFlows):
            oauth = nil
            methods = LegacyMethods(alone: legacyFlows)
            flows = legacyFlows
        }
        prefersOAuth = flows?.prefersOAuth ?? false
        password = methods.password
        singleSignOn = methods.singleSignOn
        acceptsSignInCode = methods.signInCode
        accountCreation = AccountCreationRoute(
            oauth: oauth, password: methods.password,
            singleSignOnRegisters: SingleSignOnRegistration.applies(flows: flows, versions: profile.versions))
        passwordReset = password ? .checking : .notOffered
        registration = accountCreation == .legacyRegistration ? .checking : .notOffered
        validationHosts = ValidationHosts(profile)
        icons = methods.icons
        pictures = Dictionary(methods.icons.values.map { ($0, ProviderPicture.fetching) }, uniquingKeysWith: { first, _ in first })
    }

    /// Whether the methods page sends the reset probe: it shows the password method, whose password the reset
    /// changes (DESIGN 3.22).
    package var probesPasswordReset: Bool {
        password
    }

    /// Whether the methods page sends the registration probe (DESIGN 3.22.5): its way to create an account is the
    /// legacy form, which already excludes a server with an OAuth `create` route and one whose `m.login.sso` prefers
    /// OAuth, so such a server never sees `POST /register` (EI S14).
    package var probesRegistration: Bool {
        accountCreation == .legacyRegistration
    }

    /// The same methods once the probe answered `answer` definitively, or with a temporary answer after which the
    /// probe `gaveUp` (three retries) or is retried. A page without the password method keeps no link.
    package func applying(_ answer: ResetProbeAnswer, gaveUp: Bool) -> SignInOptions {
        guard probesPasswordReset else {
            return self
        }
        var page = self
        page.passwordReset =
            switch answer {
            case .offered(let media): .offered(PasswordResetOffer(hosts: validationHosts, media: media))
            case .notOffered: .notOffered
            case .temporary: gaveUp ? .didNotAnswer : .checking
            }
        return page
    }

    /// The same methods once the registration probe answered `answer` definitively, or with a temporary answer after
    /// which the probe `gaveUp` (three retries) or is retried. A page that is not probed keeps `.notOffered`.
    package func applying(registration answer: RegistrationProbeAnswer, gaveUp: Bool) -> SignInOptions {
        guard probesRegistration else {
            return self
        }
        var page = self
        page.registration =
            switch answer {
            case .offered(let offer): .offered(offer)
            case .notOffered: .notOffered
            case .temporary: gaveUp ? .didNotAnswer : .checking
            }
        return page
    }

    /// The same methods with `fetched` as the picture of every provider whose icon is `icon`: the decoded image, or
    /// `nil` when the fetch failed or gave no image, so those buttons show the name alone.
    package func applying(picture fetched: DecodedImage?, of icon: MxcUri) -> SignInOptions {
        guard pictures[icon] != nil else {
            return self
        }
        var page = self
        page.pictures[icon] = fetched.map(ProviderPicture.picture) ?? .nameAlone
        return page
    }

    /// The icons whose pictures are still being fetched, each once however many providers share it.
    package var picturesToFetch: [MxcUri] {
        pictures.filter { $0.value == .fetching }.map(\.key).sorted()
    }

    /// What the button of `choice` draws before its name (DESIGN 3.22.5): the provider's own picture once fetched, and
    /// nothing for the server's own choice, a provider without an `icon` (whatever its `brand`) or a failed fetch.
    package func picture(of choice: SingleSignOnChoice) -> ProviderPicture {
        guard case .provider(let id, _) = choice, let icon = icons[id] else {
            return .nameAlone
        }
        return pictures[icon] ?? .nameAlone
    }

    /// The status lines under the links the probes gate (DESIGN 3.22.5): "Checking with example.org…" while a probe
    /// waits, and the weather line once one gave up. When both links wait at once, checking or given up, the line is
    /// drawn once, under Create Account… (the lower of the two), and serves as both links' hint: it checks while
    /// either probe still does, and becomes the weather line when both gave up.
    package var probeLines: ProbeLines {
        let reset = ProbeLine(passwordReset)
        let creation = ProbeLine(registration)
        if let reset, let creation {
            let shared: ProbeLine = reset == .didNotAnswer && creation == .didNotAnswer ? .didNotAnswer : .checking
            return ProbeLines(underForgotPassword: nil, underCreateAccount: shared)
        }
        return ProbeLines(underForgotPassword: reset, underCreateAccount: creation)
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

    /// The controls the methods screen shows, in order: the password fields with the legacy Create Account after them
    /// (unless the registration probe found registration closed; while it waits or after it gave up the link is drawn
    /// disabled, `registration`),
    /// each single sign-on choice, then Continue in Browser, the sign-up page's Create Account and Sign in with another
    /// device. The setup window's method page (`SetupPages`) offers the same methods from these options.
    package var controls: [SignInControl] {
        var controls: [SignInControl] = password ? [.passwordFields] : []
        if accountCreation == .legacyRegistration, registration != .notOffered {
            controls.append(.legacyRegistration)
        }
        controls += singleSignOn.map(SignInControl.singleSignOn)
        if let oauth {
            controls.append(.browser)
            if accountCreation == .oauth {
                controls.append(.oauthSignUp)
            }
            if oauth.signsInWithAnotherDevice {
                controls.append(.anotherDevice)
            }
        }
        return controls
    }
}

/// One control of the sign-in sheet's methods screen (ES 1.4.3), each starting one `SignInModel` method.
nonisolated package enum SignInControl: Sendable, Equatable {
    /// The user name and password fields with Sign In (`signIn(user:password:)`).
    case passwordFields
    /// Create Account through the legacy registration form (`requestRegistration()`).
    case legacyRegistration
    /// Continue with this single sign-on choice (`signIn(singleSignOn:)`).
    case singleSignOn(SingleSignOnChoice)
    /// Continue in Browser at the authorisation server (`signInWithOAuth(.signIn)`).
    case browser
    /// Create Account at the authorisation server's sign-up page (`signInWithOAuth(.signUp)`).
    case oauthSignUp
    /// Sign in with another device (`signInWithAnotherDevice()`).
    case anotherDevice
}

/// The one way the sheet offers to create an account (ES 1.4.3 "Registration"), so a server with both APIs never shows
/// two Create Account buttons and a server that prefers OAuth never gets `POST /register`.
nonisolated package enum AccountCreationRoute: Sendable, Equatable {
    /// The authorisation server's sign-up page (`prompt=create`), through `SignInModel.signInWithOAuth(.signUp)`.
    case oauth
    /// The legacy registration form (`POST /register`, `RegistrationModel`), through `SignInModel.requestRegistration()`.
    case legacyRegistration
    /// The browser sheet on `/login/sso/redirect` with `action=register` (DESIGN 3.22.5, route 2), through
    /// `SignInModel.createAccountInBrowser()`; `POST /register` is never sent.
    case singleSignOn

    /// The route of a server with `oauth` that offers the password method when `password` holds, the first of DESIGN
    /// 3.22.5's routes that applies: the authorisation server's sign-up page when it supports `prompt=create` (route 1);
    /// the single sign-on redirect with `action=register` when `singleSignOnRegisters` (route 2,
    /// `SingleSignOnRegistration`); otherwise the legacy form beside a password sign-in (route 3, only offered where
    /// `POST /register` may be used); otherwise none.
    init?(oauth: OAuthOffer?, password: Bool, singleSignOnRegisters: Bool) {
        if oauth?.createsAccounts == true {
            self = .oauth
        } else if singleSignOnRegisters {
            self = .singleSignOn
        } else if password {
            self = .legacyRegistration
        } else {
            return nil
        }
    }
}

/// Whether Create Account… takes DESIGN 3.22.5's route 2, the single sign-on redirect with `action=register`
/// (`registration.yaml`; v1.18 added `action`): the server's `m.login.sso` flow carries `oauth_aware_preferred: true`, or a
/// server that lists `m.login.sso` without `m.login.password` advertises v1.18 or later.
nonisolated package enum SingleSignOnRegistration {
    /// v1.18, the version that added the redirect's `action` parameter.
    package static let minimumVersion = MatrixVersion(major: 1, minor: 18)

    /// Whether route 2 applies to a server listing `flows` (none for an OAuth-only server) and advertising `versions`.
    package static func applies(flows: LoginFlows?, versions: SupportedVersions) -> Bool {
        guard let flows, flows.flow(of: .sso) != nil else {
            return false
        }
        return flows.prefersOAuth || (flows.flow(of: .password) == nil && versions.advertises(atLeast: minimumVersion))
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
    /// The `icon` of each offered identity provider that names one, by provider ID.
    let icons: [String: MxcUri]

    /// The legacy methods offered beside the OAuth API: those of `flows` when the server lists some, and none when its
    /// `m.login.sso` sets `oauth_aware_preferred`, because the OAuth API is then the only path offered (spec v1.18).
    init(beside flows: LoginFlows?) {
        guard let flows, !flows.prefersOAuth else {
            self.init(password: false, singleSignOn: [], signInCode: false, icons: [:])
            return
        }
        self.init(
            password: flows.flow(of: .password) != nil, singleSignOn: Self.singleSignOn(of: flows), signInCode: Self.signInCode(of: flows),
            icons: Self.icons(of: flows))
    }

    /// The legacy methods of a server without the OAuth API: only the single sign-on when its `m.login.sso` sets
    /// `oauth_aware_preferred` (an OAuth 2.0 aware client offers only that flow, spec v1.18), otherwise every one.
    /// A flow that prefers OAuth is offered as the server's own redirect, with no per-provider buttons (DESIGN 3.22.5).
    init(alone flows: LoginFlows) {
        guard !flows.prefersOAuth else {
            self.init(password: false, singleSignOn: flows.flow(of: .sso) == nil ? [] : [.homeserverChoice], signInCode: false, icons: [:])
            return
        }
        self.init(
            password: flows.flow(of: .password) != nil, singleSignOn: Self.singleSignOn(of: flows), signInCode: Self.signInCode(of: flows),
            icons: Self.icons(of: flows))
    }

    /// The given methods.
    private init(password: Bool, singleSignOn: [SingleSignOnChoice], signInCode: Bool, icons: [String: MxcUri]) {
        self.password = password
        self.singleSignOn = singleSignOn
        self.signInCode = signInCode
        self.icons = icons
    }

    /// The icons of the providers `flows`' `m.login.sso` names, by provider ID; a provider listed twice keeps its first.
    private static func icons(of flows: LoginFlows) -> [String: MxcUri] {
        let providers = flows.flow(of: .sso)?.identityProviders ?? []
        return Dictionary(providers.compactMap { provider in provider.icon.map { (provider.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    /// Whether `flows` lists `m.login.token` with `get_login_token: true`, the sign a client that is not signed in reads
    /// to learn that the server issues codes through `POST /login/get_token` (`login.yaml`).
    private static func signInCode(of flows: LoginFlows) -> Bool {
        flows.flow(of: .token)?.getLoginToken == true
    }

    /// The single sign-on choices of `flows`: its named providers, or the server's own page when it names none.
    private static func singleSignOn(of flows: LoginFlows) -> [SingleSignOnChoice] {
        flows.flow(of: .sso).map { flow in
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

    /// Whether the link waits, disabled, for the probe's answer, with "Checking with example.org…" under it: the
    /// waiting state the registration probe (N06) shares, so the page can draw one line when both wait (DESIGN 3.22).
    package var isChecking: Bool {
        if case .checking = self {
            return true
        }
        return false
    }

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

/// Whether the methods page draws the legacy Create Account… (DESIGN 3.22.5, route 3; decision 15).
nonisolated package enum RegistrationAvailability: Sendable, Equatable {
    /// No link from this route: the page's way to create an account is another (or none), or the probe's definitive
    /// answer found registration closed.
    case notOffered
    /// The probe has no definitive answer yet: the link is drawn disabled with "Checking with example.org…" while the
    /// probe is retried.
    case checking
    /// Three retries met temporary answers: the link stays disabled with "example.org didn't answer. Go back and
    /// continue to try again."; the next look-up of the server probes again.
    case didNotAnswer
    /// Registration is open: the link is drawn and enabled, and the Create Account page's stages follow the offer's
    /// flows.
    case offered(RegistrationOffer)

    /// The offer, when the link is enabled.
    package var offer: RegistrationOffer? {
        if case .offered(let offer) = self {
            return offer
        }
        return nil
    }
}

/// What an identity provider's button draws before its name (owner decision 16, answer 1).
nonisolated package enum ProviderPicture: Sendable, Equatable {
    /// The name alone: no `icon`, the server's own choice, or a fetch that failed or gave no image. Never a logo
    /// drawn from `brand`.
    case nameAlone
    /// The name alone for now, while the picture is fetched.
    case fetching
    /// The provider's picture, decoded, which leads the name.
    case picture(DecodedImage)

    /// The image to draw, when there is one.
    package var image: DecodedImage? {
        if case .picture(let image) = self {
            return image
        }
        return nil
    }
}

/// The status lines of the methods page's probes (DESIGN 3.22.5): at most one under each link a probe gates.
nonisolated package struct ProbeLines: Sendable, Equatable {
    /// The line under Forgot Password?.
    package let underForgotPassword: ProbeLine?
    /// The line under Create Account…, which also stands for Forgot Password? when both links wait.
    package let underCreateAccount: ProbeLine?

    /// The lines given.
    package init(underForgotPassword: ProbeLine?, underCreateAccount: ProbeLine?) {
        self.underForgotPassword = underForgotPassword
        self.underCreateAccount = underCreateAccount
    }
}

/// One probe's status line.
nonisolated package enum ProbeLine: Sendable, Equatable {
    /// "Checking with example.org…": the probe waits for a definitive answer.
    case checking
    /// "example.org didn't answer. Go back and continue to try again.": three retries met temporary answers.
    case didNotAnswer

    /// The line of the reset link, none when the link is enabled or not drawn.
    init?(_ availability: PasswordResetAvailability) {
        switch availability {
        case .checking: self = .checking
        case .didNotAnswer: self = .didNotAnswer
        case .notOffered, .offered: return nil
        }
    }

    /// The line of Create Account…, none when the link is enabled or not drawn.
    init?(_ availability: RegistrationAvailability) {
        switch availability {
        case .checking: self = .checking
        case .didNotAnswer: self = .didNotAnswer
        case .notOffered, .offered: return nil
        }
    }
}
