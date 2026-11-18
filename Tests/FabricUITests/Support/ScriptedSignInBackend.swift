import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import Synchronization

@testable import FabricUI

/// What a scripted backend was asked.
enum BackendCall: Equatable {
    /// Discovery of this input.
    case discover(DiscoveryInput)
    /// A password sign-in with this identifier.
    case password(UserIdentifier)
    /// A single sign-on sign-in with this provider, signing in or creating an account.
    case singleSignOn(SSOProvider, AuthorizationIntent)
    /// An OAuth authorisation with this intent.
    case oauth(AuthorizationIntent)
    /// A device grant.
    case deviceGrant
    /// A guest registration.
    case guest
    /// A registration of this name.
    case register(String)
    /// An availability check of this name.
    case availability(String)
    /// A validity check of this registration token.
    case tokenValidity(String)
    /// A reset link or code request for this contact.
    case resetRequest(ResetContact)
    /// A Resend of a reset session (another message, the session kept).
    case resetResend(ResetContact)
    /// A reset code submission of this code text.
    case resetCode(String)
    /// A reset to this password text, with this choice for the other sessions.
    case reset(String, OtherSessions)
    /// A sign-in with this login token (a code from another device).
    case loginToken(String)
}

/// A sign-in backend whose every answer the test scripts, and which records what it was asked.
final class ScriptedSignInBackend: SignInBackend, Sendable {
    /// The scripted answers.
    struct Script: Sendable {
        /// Discovery's answer.
        var discovery: @Sendable (DiscoveryInput) async -> DiscoveryOutcome = { _ in .failed(.cancelled) }
        /// The password sign-in.
        var password: @Sendable () async throws(SignInFailure) -> SignedInSession = { throw .wrongCredentials }
        /// The single sign-on sign-in.
        var singleSignOn: @Sendable () async throws(SignInFailure) -> SignedInSession = { throw .cancelled }
        /// The OAuth authorisation.
        var oauth: @Sendable () async throws(OAuthFailure) -> SignedInSession = { throw .cancelled }
        /// The single sign-on sign-in told how its finishing goes through the observer it was given; when set it answers
        /// instead of `singleSignOn`.
        var watchedSingleSignOn: (@Sendable (any SignInFinishObserver) async throws(SignInFailure) -> SignedInSession)?
        /// The OAuth authorisation told the same; when set it answers instead of `oauth`.
        var watchedOAuth: (@Sendable (any SignInFinishObserver) async throws(OAuthFailure) -> SignedInSession)?
        /// The device grant, with the presenter it shows its prompt through.
        var deviceGrant: @Sendable (any DeviceGrantPresenter) async throws(OAuthFailure) -> SignedInSession = { _ in throw .cancelled }
        /// The guest registration.
        var guest: @Sendable () async throws(SignInFailure) -> GuestSession = { throw .methodNotOffered }
        /// The registration, with the responder that answers its stages.
        var register: @Sendable (any UIAResponder) async throws(SignInFailure) -> SignedInSession = { _ in throw .cancelled }
        /// The availability check.
        var availability: @Sendable () async throws(NetworkFailure) -> Bool = { true }
        /// The registration-token validity check, given the token.
        var tokenValidity: @Sendable (String) async throws(NetworkFailure) -> Bool = { _ in true }
        /// The reset link or code request, given the contact and the hosts.
        var resetRequest: @Sendable (ResetContact, ValidationHosts) async throws(NetworkFailure) -> PasswordResetRequest = { _, _ in
            .notOffered
        }
        /// The resend of a reset session: by default the same session, sent again.
        var resetResend: @Sendable (PasswordResetSession) async throws(NetworkFailure) -> PasswordResetRequest = { session in .sent(session) }
        /// The reset code submission.
        var resetCode: @Sendable (PasswordResetSession) async throws(NetworkFailure) -> TokenSubmission = { _ in .wrongCode }
        /// The reset, given the session it was asked with.
        var reset: @Sendable (PasswordResetSession) async throws(NetworkFailure) -> PasswordResetOutcome = { _ in .notOffered }
        /// The sign-in with a login token, given the token.
        var loginToken: @Sendable (String) async throws(SignInFailure) -> SignedInSession = { _ in throw .wrongCredentials }
        /// The registration probe's answer, given how it behaves offline; registration open with a dummy stage by default,
        /// so a legacy page offers Create Account… as before the probe existed.
        var registrationProbe: @Sendable (OfflineBehavior) async -> RegistrationProbeAnswer = { _ in .offered(ScriptedSignInBackend.openRegistration) }
        /// The identity provider picture fetch, given the icon; nothing to draw by default.
        var providerIcon: @Sendable (MxcUri) async -> IdentityProviderIconFetch = { _ in .unavailable }

        /// A script that answers every call with a failure.
        init() {}
    }

    /// The offer of the default registration probe answer: one flow of `m.login.dummy`.
    static let openRegistration = RegistrationOffer(flows: [UIAFlow(stages: [.dummy])])

    /// The scripted answers.
    private let script: Script
    /// The registration probes so far, by how each behaves offline; kept apart from `calls`, whose order the sign-in
    /// tests read, because the probe runs beside the identity provider pictures in no fixed order.
    private let registrationProbeLog = Mutex<[OfflineBehavior]>([])
    /// The icons whose pictures were fetched, in call order.
    private let iconLog = Mutex<[MxcUri]>([])
    /// The calls so far.
    private let log = Mutex<[BackendCall]>([])
    /// The client secret and attempt of every reset request.
    private let resetSendLog = Mutex<[ResetSend]>([])
    /// The hosts each registration was asked on, in call order, so a test can say exactly which homeserver, identity
    /// server and issuer a phone stage's code could go to.
    private let registrationLog = Mutex<[ValidationHosts]>([])
    /// The count of the calls, which a test waits on (`untilCalls(_:)`).
    private let arrivals = Arrivals()

    /// A backend answering by `script`.
    init(_ script: Script) {
        self.script = script
    }

    /// The calls so far, in order.
    var calls: [BackendCall] {
        log.withLock { $0 }
    }

    /// The registration probes so far, by how each behaves offline, in order.
    var registrationProbes: [OfflineBehavior] {
        registrationProbeLog.withLock { $0 }
    }

    /// The icons fetched so far, in order.
    var iconFetches: [MxcUri] {
        iconLog.withLock { $0 }
    }

    /// The hosts of each registration so far, in order.
    var registrationHosts: [ValidationHosts] {
        registrationLog.withLock { $0 }
    }

    /// Returns once the backend received at least `count` calls (an event, never a poll), or when the calling task is
    /// cancelled, so a test races it against the model settling (`StateModel.awaitArrival(_:_:sourceLocation:)`).
    func untilCalls(_ count: Int) async {
        await arrivals.until(count)
    }

    /// Records `call` and counts it.
    private func record(_ call: BackendCall) {
        log.withLock { $0.append(call) }
        arrivals.record()
    }

    /// Records and answers discovery.
    func discover(_ input: DiscoveryInput) async -> DiscoveryOutcome {
        record(.discover(input))
        return await script.discovery(input)
    }

    /// Records and answers a password sign-in.
    func signIn(user: UserIdentifier, password: Passphrase, on homeserver: HomeserverURL, deviceName: String?) async throws(SignInFailure)
        -> SignedInSession
    {
        record(.password(user))
        return try await script.password()
    }

    /// Records and answers a single sign-on sign-in.
    func signInWithSSO(
        on homeserver: HomeserverURL, provider: SSOProvider, intent: AuthorizationIntent, deviceName: String?, observer: any SignInFinishObserver
    ) async throws(SignInFailure) -> SignedInSession {
        record(.singleSignOn(provider, intent))
        if let watched = script.watchedSingleSignOn {
            return try await watched(observer)
        }
        return try await script.singleSignOn()
    }

    /// Records and answers an OAuth authorisation.
    func signInWithOAuth(
        metadata: AuthServerMetadata, on homeserver: HomeserverURL, intent: AuthorizationIntent, observer: any SignInFinishObserver
    ) async throws(OAuthFailure) -> SignedInSession {
        record(.oauth(intent))
        if let watched = script.watchedOAuth {
            return try await watched(observer)
        }
        return try await script.oauth()
    }

    /// Records and answers a device grant.
    func signInWithDeviceGrant(metadata: AuthServerMetadata, on homeserver: HomeserverURL, presenter: any DeviceGrantPresenter) async throws(OAuthFailure)
        -> SignedInSession
    {
        record(.deviceGrant)
        return try await script.deviceGrant(presenter)
    }

    /// Records and answers a guest registration.
    func signInAsGuest(on homeserver: HomeserverURL, deviceName: String?) async throws(SignInFailure) -> GuestSession {
        record(.guest)
        return try await script.guest()
    }

    /// Records the registration with its hosts and answers it.
    func register(username: String, password: StrongPassword, on hosts: ValidationHosts, deviceName: String?, responder: any UIAResponder)
        async throws(SignInFailure) -> SignedInSession
    {
        registrationLog.withLock { $0.append(hosts) }
        record(.register(username))
        return try await script.register(responder)
    }

    /// Records and answers an availability check.
    func usernameIsAvailable(_ username: String, on homeserver: HomeserverURL) async throws(NetworkFailure) -> Bool {
        record(.availability(username))
        return try await script.availability()
    }

    /// Records and answers a registration-token validity check.
    func registrationTokenIsValid(_ token: String, on homeserver: HomeserverURL) async throws(NetworkFailure) -> Bool {
        record(.tokenValidity(token))
        return try await script.tokenValidity(token)
    }

    /// Records and answers a registration probe.
    func probeRegistration(on homeserver: HomeserverURL, whenOffline: OfflineBehavior) async -> RegistrationProbeAnswer {
        registrationProbeLog.withLock { $0.append(whenOffline) }
        return await script.registrationProbe(whenOffline)
    }

    /// Records and answers an identity provider picture fetch.
    func identityProviderIcon(_ icon: MxcUri, on homeserver: HomeserverURL) async -> IdentityProviderIconFetch {
        iconLog.withLock { $0.append(icon) }
        return await script.providerIcon(icon)
    }

    /// Records and answers a reset link or code request.
    func requestPasswordReset(_ contact: ResetContact, hosts: ValidationHosts, send: ResetSend) async throws(NetworkFailure) -> PasswordResetRequest {
        record(.resetRequest(contact))
        resetSendLog.withLock { $0.append(send) }
        return try await script.resetRequest(contact, hosts)
    }

    /// The client secret and attempt of every reset request, in order.
    var resetSends: [ResetSend] {
        resetSendLog.withLock { $0 }
    }

    /// Records and answers a resend.
    func resendPasswordReset(_ session: PasswordResetSession) async throws(NetworkFailure) -> PasswordResetRequest {
        record(.resetResend(session.contact))
        return try await script.resetResend(session)
    }

    /// Records and answers a reset code submission.
    func submitPasswordResetCode(_ code: ValidationCode, for session: PasswordResetSession) async throws(NetworkFailure) -> TokenSubmission {
        record(.resetCode(code.revealForSubmission()))
        return try await script.resetCode(session)
    }

    /// Records and answers a reset.
    func resetPassword(_ session: PasswordResetSession, to newPassword: StrongPassword, otherSessions: OtherSessions) async throws(NetworkFailure)
        -> PasswordResetOutcome
    {
        record(.reset(newPassword.passphrase.revealForAuthentication(), otherSessions))
        return try await script.reset(session)
    }

    /// Records and answers a sign-in with a login token.
    func signIn(loginToken: String, on homeserver: HomeserverURL, deviceName: String?) async throws(SignInFailure) -> SignedInSession {
        record(.loginToken(loginToken))
        return try await script.loginToken(loginToken)
    }
}

/// Account completion that answers with a scripted account or failure and records the sessions it was given, after
/// the gate it was given (if any) opens.
final class ScriptedAccountCompletion: AccountCompleting, Sendable {
    /// What completion answers.
    private let result: Result<AccountKey, AccountCreationFailure>
    /// The gate every completion waits at after being recorded, when the test holds completions back.
    private let gate: Gate?
    /// The grants completed so far.
    private let completed = Mutex<[AccountGrant]>([])

    /// A completion answering `result`, once `gate` (when given) is open.
    init(_ result: Result<AccountKey, AccountCreationFailure>, holdingAt gate: Gate? = nil) {
        self.result = result
        self.gate = gate
    }

    /// The member sessions completed so far.
    var sessions: [SignedInSession] {
        completed.withLock { grants in
            grants.compactMap { grant in
                guard case .member(let session) = grant else {
                    return nil
                }
                return session
            }
        }
    }

    /// Every grant completed so far.
    var grants: [AccountGrant] {
        completed.withLock { $0 }
    }

    /// Records the grant, waits at the gate and answers.
    func complete(_ grant: AccountGrant) async throws(AccountCreationFailure) -> AccountKey {
        completed.withLock { $0.append(grant) }
        await gate?.wait()
        return try result.get()
    }
}
