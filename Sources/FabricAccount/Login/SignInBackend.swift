package import FabricAPI
package import FabricCore

/* Declared here, beside the type that conforms, not in FabricPresentation: a conformance of another module's type is
   an extension of it, and every declaration edit in the extending module then recompiles every file that uses the type. */

/// What the sign-in and registration sheets need from EI's sign-in executor (ES 1.4.3, EI 1.9): discovery, the
/// ways to obtain a session (a code generated on another device among them), the sign-up form's checks, and the
/// signed-out password reset ("Forgot Password?"). `SignInFlows` is the production conformance; tests script the
/// answers, so every failure the executor can report is rendered without a server.
///
/// ```swift
/// let model = SignInModel(backend: flows, accounts: creation, deviceName: "Fabric on this Mac")
/// ```
nonisolated package protocol SignInBackend: Sendable {
    /// Resolves what the user typed to a homeserver profile or the specific problem.
    func discover(_ input: DiscoveryInput) async -> DiscoveryOutcome

    /// Signs in with a password.
    func signIn(user: UserIdentifier, password: Passphrase, on homeserver: HomeserverURL, deviceName: String?) async throws(SignInFailure)
        -> SignedInSession

    /// Signs in through single sign-on; `observer` hears how the requests after the browser's return go.
    func signInWithSSO(
        on homeserver: HomeserverURL, provider: SSOProvider, intent: AuthorizationIntent, deviceName: String?, observer: any SignInFinishObserver
    ) async throws(SignInFailure) -> SignedInSession

    /// Signs in (or creates an account) through OAuth 2.0; `observer` hears how the requests after the browser's return
    /// go.
    func signInWithOAuth(
        metadata: AuthServerMetadata, on homeserver: HomeserverURL, intent: AuthorizationIntent, observer: any SignInFinishObserver
    ) async throws(OAuthFailure) -> SignedInSession

    /// Signs in with the device authorisation grant, showing its prompt through `presenter` while it polls.
    func signInWithDeviceGrant(metadata: AuthServerMetadata, on homeserver: HomeserverURL, presenter: any DeviceGrantPresenter) async throws(OAuthFailure)
        -> SignedInSession

    /// Registers a guest (`POST /register?kind=guest` with only the device's display name, EI 1.36).
    func signInAsGuest(on homeserver: HomeserverURL, deviceName: String?) async throws(SignInFailure) -> GuestSession

    /// Registers a legacy account on the homeserver of `hosts` through the UIA engine, answering its user stages
    /// through `responder`; the password passed the strength rule, and a phone stage's code goes only to a host
    /// `hosts` admits.
    func register(username: String, password: StrongPassword, on hosts: ValidationHosts, deviceName: String?, responder: any UIAResponder)
        async throws(SignInFailure) -> SignedInSession

    /// Whether `username` is free on `homeserver`.
    func usernameIsAvailable(_ username: String, on homeserver: HomeserverURL) async throws(NetworkFailure) -> Bool

    /// Whether the server would accept `token` as a registration token (`GET .../validity`), so the sign-up form
    /// can ask for a mistyped token again before it spends a stage attempt on it.
    func registrationTokenIsValid(_ token: String, on homeserver: HomeserverURL) async throws(NetworkFailure) -> Bool

    /// The registration probe of the methods page (DESIGN 3.22.5, route 3): whether `homeserver` accepts new accounts
    /// through the legacy form, and with which flows. Never throws: a failure is a definitive or temporary answer.
    func probeRegistration(on homeserver: HomeserverURL, whenOffline: OfflineBehavior) async -> RegistrationProbeAnswer

    /// The picture of an identity provider button (owner decision 16, answer 1): the `icon` of an `m.login.sso`
    /// provider, read from `homeserver` without an access token. Never throws: a failure draws the name alone.
    func identityProviderIcon(_ icon: MxcUri, on homeserver: HomeserverURL) async -> IdentityProviderIconFetch

    /// "Forgot Password?": asks the homeserver of `hosts` to send a reset link or code to `contact`, with the client secret
    /// and attempt `send` (a fresh pair opens a new session; the same pair again is a retry without a second message).
    func requestPasswordReset(_ contact: ResetContact, hosts: ValidationHosts, send: ResetSend) async throws(NetworkFailure) -> PasswordResetRequest

    /// Resend Email and Resend Code: another message for `session`, which keeps its validation session.
    func resendPasswordReset(_ session: PasswordResetSession) async throws(NetworkFailure) -> PasswordResetRequest

    /// Submits the reset code the user typed to the `submit_url` of `session`'s token request.
    func submitPasswordResetCode(_ code: ValidationCode, for session: PasswordResetSession) async throws(NetworkFailure) -> TokenSubmission

    /// Sets the new password, which passed the strength rule, through the unauthenticated `POST /account/password`;
    /// signs nothing in.
    func resetPassword(_ session: PasswordResetSession, to newPassword: StrongPassword, otherSessions: OtherSessions) async throws(NetworkFailure)
        -> PasswordResetOutcome

    /// Signs in with a login token (`m.login.token`) generated on another signed-in device (`POST /login/get_token`).
    func signIn(loginToken: String, on homeserver: HomeserverURL, deviceName: String?) async throws(SignInFailure) -> SignedInSession
}

/// The production conformance: every requirement is a method of the same name and shape on the executor.
extension SignInFlows: SignInBackend {}

/// Turns a grant into an account: EI's store creation after the first successful sign-in (ES 1.4.3, backbone 2.6; EI
/// 1.9, 1.36). The production conformance is the sign-in composition's, which completes a member grant of a stored
/// guest's user as `replacingGuest` before `AccountCreation` runs.
nonisolated package protocol AccountCompleting: Sendable {
    /// Creates the registry row, the sealing key and the store for `grant` and returns the account.
    func complete(_ grant: AccountGrant) async throws(AccountCreationFailure) -> AccountKey
}

/// The plain completion: `create(for:)` as given.
extension AccountCreation: AccountCompleting {
    /// Forwards to `create(for:)`.
    package func complete(_ grant: AccountGrant) async throws(AccountCreationFailure) -> AccountKey {
        try await create(for: grant)
    }
}
