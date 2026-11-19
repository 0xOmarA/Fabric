package import FabricAPI
package import FabricCore

/// Legacy registration and login-token generation through the UIA engine (EI 1.9).
extension SignInFlows {
    /// Registers `username` with `password` through `POST /register` on the homeserver of `hosts`, answering its
    /// UIA flows with the planner (registration token, terms, email, phone, dummy, and the fallback page for any other
    /// stage, or for a phone stage whose medium the server refuses (`M_THREEPID_MEDIUM_NOT_SUPPORTED`) or whose
    /// `submit_url` is malformed or on a host `hosts` does not admit; a number in use or denied is asked for again with
    /// the refusal shown). The phone code goes only to a host `hosts` admits, checked again when it is sent. The new
    /// device asks for a refresh token, like a password sign-in (owner decision 11). The password is a
    /// `StrongPassword`, so a weak one never reaches the server; a server whose own policy still refuses it answers
    /// `M_WEAK_PASSWORD`, which ends as `SignInFailure.weakPassword`.
    package func register(
        username: String, password: StrongPassword, on hosts: ValidationHosts, deviceName: String? = nil, responder: any UIAResponder
    ) async throws(SignInFailure) -> SignedInSession {
        let sender = sender
        let options = options()
        let homeserver = hosts.homeserver
        let driver = UIADriver(
            authenticator: authenticator, responder: responder,
            emailTokens: RegistrationEmailTokens(sender: sender, homeserver: homeserver, options: options),
            phone: .native(RegistrationPhoneTokens(sender: sender, hosts: hosts, options: options)))
        let received: Received<RegisterResponse>
        do throws(UIAFailure) {
            received = try await driver.run(context: UIAContext(homeserver: homeserver, user: .user(username))) {
                auth throws(NetworkFailure) in
                try await sender.send(
                    Register(
                        request: RegisterRequest(
                            auth: auth, username: username, password: password.passphrase, initialDeviceDisplayName: deviceName,
                            inhibitLogin: false, refreshToken: true)),
                    scope: .anonymous(homeserver), options: options)
            }
        } catch {
            switch error {
            case .abandoned(.failed(let failure)): throw SignInFailure(failure)
            case .abandoned(let reason): throw .interactiveAuthentication(reason)
            }
        }
        let response = received.value
        guard let access = response.accessToken, let device = response.deviceId else {
            throw .network(.localFault(.unclassifiedTransportOutcome))
        }
        let tokens = IssuedTokens(
            access: access, refresh: RefreshTokenGrant(response.refreshToken),
            lifetime: TokenLifetime(milliseconds: response.expiresInMs), issuedAt: issueInstant(of: received))
        return SignedInSession(homeserver: homeserver, userId: response.userId, deviceId: device, api: .legacy, tokens: tokens, signIn: .password)
    }

    /// Whether `token` is a registration token the server would accept (`GET .../validity`), for the sheet to
    /// check before it answers the `m.login.registration_token` stage.
    package func registrationTokenIsValid(_ token: String, on homeserver: HomeserverURL) async throws(NetworkFailure) -> Bool {
        try await sender.read(RegistrationTokenValidity(token: token), scope: .anonymous(homeserver), options: readOptions())
            .value.valid
    }

    /// Whether `username` is free on `homeserver` (`GET /register/available`). The server answers 200 only for a
    /// free name, so a 200 without the flag means free; taken or invalid names fail with the server's
    /// `M_USER_IN_USE` or `M_INVALID_USERNAME`.
    package func usernameIsAvailable(_ username: String, on homeserver: HomeserverURL) async throws(NetworkFailure) -> Bool {
        try await sender.read(CheckUsernameAvailability(username: username), scope: .anonymous(homeserver), options: readOptions())
            .value.available ?? true
    }

    /// Generates a login token for signing in another device (`POST /login/get_token`, UIA-guarded; the sheet
    /// offers it only when the server's `m.get_login_token` capability allows it).
    package func generateLoginToken(
        for account: AccountKey, on homeserver: HomeserverURL, user: UserIdentifier, responder: any UIAResponder,
        pageOpener: (any BrowserPageOpener)? = nil
    ) async throws(UIAFailure) -> GenerateLoginTokenResponse {
        let sender = sender
        let options = options()
        let driver = UIADriver(
            authenticator: authenticator, responder: responder, emailTokens: NoEmailStage(), phone: .fallbackPage, pageOpener: pageOpener)
        return try await driver.run(context: UIAContext(homeserver: homeserver, user: user)) { auth throws(NetworkFailure) in
            try await sender.send(
                GenerateLoginToken(request: GenerateLoginTokenRequest(auth: auth)), scope: .account(account), options: options
            ).value
        }
    }
}

/// `POST /register/email/requestToken` for the email stage of registration.
private struct RegistrationEmailTokens: UIAEmailTokens {
    /// The coordinator.
    let sender: any RequestSender
    /// The homeserver being registered with.
    let homeserver: HomeserverURL
    /// The registration's request options.
    let options: SendOptions

    /// Requests the validation mail and returns the session it opened, `submit_url` included.
    func requestToken(address: String, clientSecret: String) async throws(NetworkFailure) -> ThreePidValidation {
        let answer = try await sender.send(
            RequestTokenToRegisterEmail(
                request: RequestEmailValidation(clientSecret: clientSecret, email: address, sendAttempt: 1)),
            scope: .anonymous(homeserver), options: options
        ).value
        return try ThreePidValidation(clientSecret: clientSecret, answer: answer)
    }
}

/// `POST /register/msisdn/requestToken` for the phone stage of registration, and the code's submission to the
/// answer's `submit_url` through `ValidationTokens`, on the hosts the registration's server admits.
struct RegistrationPhoneTokens: UIAPhoneTokens {
    /// The coordinator.
    let sender: any RequestSender
    /// The homeserver being registered with and the hosts its codes may go to.
    let hosts: ValidationHosts
    /// The registration's request options.
    let options: SendOptions

    /// Requests the text message and returns the server's answer.
    func requestToken(number: PhoneNumber, clientSecret: String, sendAttempt: Int64) async throws(NetworkFailure)
        -> RequestTokenResponse
    {
        try await sender.send(
            RequestTokenToRegisterMSISDN(
                request: RequestMsisdnValidation(
                    clientSecret: clientSecret, country: number.country, phoneNumber: number.number, sendAttempt: sendAttempt)),
            scope: .anonymous(hosts.homeserver), options: options
        ).value
    }

    /// Submits the code at its `submit_url`, without an access token, once `hosts` admitted it.
    func submitCode(_ code: ValidationCode, for validation: ThreePidValidation) async throws(NetworkFailure) -> TokenSubmission {
        try await ValidationTokens(sender: sender, whenOffline: options.whenOffline)
            .submit(token: code, for: validation, hosts: hosts, trace: options.trace)
    }
}

/// The email source of an operation whose flows have no email stage Fabric answers.
private struct NoEmailStage: UIAEmailTokens {
    /// Refuses: the operation cannot validate an address.
    func requestToken(address: String, clientSecret: String) async throws(NetworkFailure) -> ThreePidValidation {
        throw .rejected(.threepidMediumNotSupported, status: 400)
    }
}
