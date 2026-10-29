import FabricAPI
import FabricAccount
import FabricCore
import Synchronization

@testable import FabricUI

/// A gate a scripted call waits at until the test opens it, so a test controls when a request ends.
actor Gate {
    /// Whether the gate was opened.
    private var isOpen = false
    /// The callers waiting for it.
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Returns once the gate is open.
    func wait() async {
        if isOpen {
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Opens the gate and releases every waiter.
    func open() {
        isOpen = true
        let released = waiters
        waiters = []
        for waiter in released {
            waiter.resume()
        }
    }
}

/// What a scripted backend was asked.
enum BackendCall: Equatable {
    /// Discovery of this input.
    case discover(DiscoveryInput)
    /// A password sign-in with this identifier.
    case password(UserIdentifier)
    /// A single sign-on sign-in with this provider.
    case singleSignOn(SSOProvider)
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
    /// A reset probe, failing at once offline or waiting for the network.
    case resetProbe(OfflineBehavior)
    /// A reset link or code request for this contact.
    case resetRequest(ResetContact)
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
        /// The reset probe's answer, given how it behaves offline; no link by default.
        var resetProbe: @Sendable (OfflineBehavior) async -> ResetProbeAnswer = { _ in .notOffered }
        /// The reset link or code request, given the contact and the hosts.
        var resetRequest: @Sendable (ResetContact, ValidationHosts) async throws(NetworkFailure) -> PasswordResetRequest = { _, _ in
            .notOffered
        }
        /// The reset code submission.
        var resetCode: @Sendable (PasswordResetSession) async throws(NetworkFailure) -> TokenSubmission = { _ in .wrongCode }
        /// The reset, given the session it was asked with.
        var reset: @Sendable (PasswordResetSession) async throws(NetworkFailure) -> PasswordResetOutcome = { _ in .notOffered }
        /// The sign-in with a login token, given the token.
        var loginToken: @Sendable (String) async throws(SignInFailure) -> SignedInSession = { _ in throw .wrongCredentials }

        /// A script that answers every call with a failure.
        init() {}
    }

    /// The scripted answers.
    private let script: Script
    /// The calls so far and the tests waiting for a number of them.
    private let log = Mutex(CallLog())

    /// A backend answering by `script`.
    init(_ script: Script) {
        self.script = script
    }

    /// The calls so far, in order.
    var calls: [BackendCall] {
        log.withLock { $0.calls }
    }

    /// Returns once the backend received at least `count` calls, so a test waits for the call itself (an event, never
    /// a poll) before it reads `calls` or moves the clock.
    func untilCalls(_ count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let reached = log.withLock { log -> Bool in
                guard log.calls.count < count else {
                    return true
                }
                log.waiters.append(CallWaiter(count: count, continuation: continuation))
                return false
            }
            if reached {
                continuation.resume()
            }
        }
    }

    /// Records `call` and releases the tests waiting for this many calls.
    private func record(_ call: BackendCall) {
        let released = log.withLock { log -> [CheckedContinuation<Void, Never>] in
            log.calls.append(call)
            let reached = log.waiters.filter { $0.count <= log.calls.count }
            log.waiters.removeAll { $0.count <= log.calls.count }
            return reached.map(\.continuation)
        }
        for continuation in released {
            continuation.resume()
        }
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
    func signInWithSSO(on homeserver: HomeserverURL, provider: SSOProvider, intent: AuthorizationIntent, deviceName: String?) async throws(SignInFailure)
        -> SignedInSession
    {
        record(.singleSignOn(provider))
        return try await script.singleSignOn()
    }

    /// Records and answers an OAuth authorisation.
    func signInWithOAuth(metadata: AuthServerMetadata, on homeserver: HomeserverURL, intent: AuthorizationIntent) async throws(OAuthFailure)
        -> SignedInSession
    {
        record(.oauth(intent))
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

    /// Records and answers a registration.
    func register(username: String, password: StrongPassword, on homeserver: HomeserverURL, deviceName: String?, responder: any UIAResponder)
        async throws(SignInFailure) -> SignedInSession
    {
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

    /// Records and answers a reset probe.
    func probePasswordReset(on homeserver: HomeserverURL, whenOffline: OfflineBehavior) async -> ResetProbeAnswer {
        record(.resetProbe(whenOffline))
        return await script.resetProbe(whenOffline)
    }

    /// Records and answers a reset link or code request.
    func requestPasswordReset(_ contact: ResetContact, hosts: ValidationHosts) async throws(NetworkFailure) -> PasswordResetRequest {
        record(.resetRequest(contact))
        return try await script.resetRequest(contact, hosts)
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

/// The calls a scripted backend received and the tests waiting for a number of them.
private struct CallLog {
    /// The calls, in order.
    var calls: [BackendCall] = []
    /// The tests waiting until the log holds a number of calls.
    var waiters: [CallWaiter] = []
}

/// A test waiting until a scripted backend received `count` calls.
private struct CallWaiter {
    /// The number of calls it waits for.
    let count: Int
    /// How to wake it.
    let continuation: CheckedContinuation<Void, Never>
}
