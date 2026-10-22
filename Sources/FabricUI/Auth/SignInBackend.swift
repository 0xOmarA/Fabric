package import FabricAPI
package import FabricAccount
package import FabricCore

/// What the sign-in and registration sheets need from EI's sign-in executor (ES 1.4.3, EI 1.9): discovery, the
/// ways to obtain a session (a code generated on another device among them), and the sign-up form's checks.
/// `SignInFlows` is the production conformance; tests script the answers, so every failure the executor can report is
/// rendered without a server.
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

    /// Signs in through single sign-on.
    func signInWithSSO(on homeserver: HomeserverURL, provider: SSOProvider, intent: AuthorizationIntent, deviceName: String?) async throws(SignInFailure)
        -> SignedInSession

    /// Signs in (or creates an account) through OAuth 2.0.
    func signInWithOAuth(metadata: AuthServerMetadata, on homeserver: HomeserverURL, intent: AuthorizationIntent) async throws(OAuthFailure)
        -> SignedInSession

    /// Signs in with the device authorisation grant, showing its prompt through `presenter` while it polls.
    func signInWithDeviceGrant(metadata: AuthServerMetadata, on homeserver: HomeserverURL, presenter: any DeviceGrantPresenter) async throws(OAuthFailure)
        -> SignedInSession

    /// Registers a legacy account through the UIA engine, answering its user stages through `responder`.
    func register(username: String, password: Passphrase, on homeserver: HomeserverURL, deviceName: String?, responder: any UIAResponder)
        async throws(SignInFailure) -> SignedInSession

    /// Whether `username` is free on `homeserver`.
    func usernameIsAvailable(_ username: String, on homeserver: HomeserverURL) async throws(NetworkFailure) -> Bool

    /// Whether the server would accept `token` as a registration token (`GET .../validity`), so the sign-up form
    /// can ask for a mistyped token again before it spends a stage attempt on it.
    func registrationTokenIsValid(_ token: String, on homeserver: HomeserverURL) async throws(NetworkFailure) -> Bool

    /// Signs in with a login token (`m.login.token`) generated on another signed-in device (`POST /login/get_token`).
    func signIn(loginToken: String, on homeserver: HomeserverURL, deviceName: String?) async throws(SignInFailure) -> SignedInSession
}

/// The production conformance: every requirement is a method of the same name and shape on the executor.
extension SignInFlows: SignInBackend {}

/// Turns a session into an account: EI's store creation after the first successful sign-in (ES 1.4.3, backbone
/// 2.6). `AccountCreation` is the production conformance.
nonisolated package protocol AccountCompleting: Sendable {
    /// Creates the registry row, the sealing key and the store for `session` and returns the account.
    func complete(_ session: SignedInSession) async throws(AccountCreationFailure) -> AccountKey
}

/// The production completion.
extension AccountCreation: AccountCompleting {
    /// Forwards to `create(for:)`.
    package func complete(_ session: SignedInSession) async throws(AccountCreationFailure) -> AccountKey {
        try await create(for: session)
    }
}
