package import FabricAPI
internal import FabricCore

/// "Forgot Password?" for a user who cannot sign in (EI 1.34, ES 1.4.3; `password_management.yaml`): the
/// homeserver mails a link or texts a code to an email address or phone number on the account, and once the user
/// followed the link or Fabric submitted the code, an unauthenticated `POST /account/password` completes the
/// `m.login.email.identity` or `m.login.msisdn` stage with that validation session and sets the new password.
///
/// It reaches the sign-in sheet through `SignInFlows` (the sheet's `SignInBackend`) on a server whose discovery
/// offers legacy password sign-in. Every request is anonymous: a reset holds no credential, stores nothing and
/// never signs in by itself; the user signs in with the new password afterwards. A session whose link was not
/// followed yet stays usable: the user follows it and tries again without asking for a new mail.
///
/// ```swift
/// let reset = PasswordReset(sender: coordinator)
/// guard case .sent(let session) = try await reset.request(.email("alice@example.org"), hosts: ValidationHosts(profile)) else { return }
/// // the user follows the link (or types the code: try await reset.submit(code: code, for: session))
/// let outcome = try await reset.reset(session, to: Passphrase(typed), otherSessions: .signOut)
/// ```
package struct PasswordReset: Sendable {
    /// The coordinator.
    private let sender: any RequestSender
    /// The token requests and the code submission, failing at once offline like every sign-in request.
    private let tokens: ValidationTokens

    /// A reset through `sender`.
    package init(sender: any RequestSender) {
        self.sender = sender
        tokens = ValidationTokens(sender: sender, whenOffline: .failImmediately)
    }

    /// Asks the homeserver of `hosts` to send a reset link or code to `contact`
    /// (`POST /account/password/{email,msisdn}/requestToken`). The server's refusals of the contact are outcomes;
    /// every other failure is thrown.
    ///
    /// `send` is the client secret and `send_attempt` (`ResetSend`): a fresh one opens a new session, the same one again is
    /// a retry the server answers without a second message, and `next()` of a session's own is a resend that keeps it.
    package func request(_ contact: ResetContact, hosts: ValidationHosts, send: ResetSend = .fresh()) async throws(NetworkFailure)
        -> PasswordResetRequest
    {
        let validation: ThreePidValidation
        do throws(NetworkFailure) {
            switch contact {
            case .email(let address):
                validation = try await tokens.passwordResetEmail(address, at: hosts.homeserver, trace: .random(), send: send)
            case .phone(let number):
                validation = try await tokens.passwordResetPhone(number, at: hosts.homeserver, trace: .random(), send: send)
            }
        } catch {
            switch error {
            case .rejected(.threepidNotFound, _): return .contactNotFound
            case .rejected(.threepidDenied, _): return .contactRefused
            case .rejected(.threepidMediumNotSupported, _), .rejected(.unrecognized, _): return .notOffered
            default: throw error
            }
        }
        return .sent(PasswordResetSession(contact: contact, validation: validation, hosts: hosts, interactiveSession: nil, send: send))
    }

    /// Resend Email and Resend Code (audit once-and-order-3, N-2): asks the server to send another message for `session`
    /// with the same client secret and a `send_attempt` one higher, so the server keeps the validation session and the
    /// earlier email or code stays good; the session's interactive-authentication session is kept too.
    package func resend(_ session: PasswordResetSession) async throws(NetworkFailure) -> PasswordResetRequest {
        switch try await request(session.contact, hosts: session.hosts, send: session.send.next()) {
        case .sent(let again):
            return .sent(
                PasswordResetSession(
                    contact: session.contact, validation: again.validation, hosts: session.hosts, interactiveSession: session.interactiveSession,
                    send: again.send))
        case .contactNotFound: return .contactNotFound
        case .contactRefused: return .contactRefused
        case .notOffered: return .notOffered
        }
    }

    /// Submits the code the user typed for `session` to the `submit_url` of its token request
    /// (`ValidationTokens.submit(token:for:hosts:trace:)`).
    package func submit(code: ValidationCode, for session: PasswordResetSession) async throws(NetworkFailure) -> TokenSubmission {
        try await tokens.submit(token: code, for: session.validation, hosts: session.hosts, trace: .random())
    }

    /// Sets `newPassword` through the unauthenticated `POST /account/password`, with `logout_devices` as
    /// `otherSessions` says (the spec's default is to sign them out).
    ///
    /// The first attempt of a session asks without `auth` to learn the server's interactive-authentication session
    /// and flows, then answers the identity stage of the session's medium with `threepid_creds` (the validation's
    /// `sid` and client secret). A server whose flows have no flow made of that stage alone does not offer the reset
    /// (`.notOffered`). When the server still wants the stage (the link was not followed, the code not submitted),
    /// the answer is `.awaitingValidation` with the session to try again with. The password is a `StrongPassword`, so a
    /// weak one never reaches the server (the one strength rule, CR-W11-22); a server whose own policy still refuses it
    /// answers `.weakPassword`.
    package func reset(_ session: PasswordResetSession, to newPassword: StrongPassword, otherSessions: OtherSessions)
        async throws(NetworkFailure) -> PasswordResetOutcome
    {
        var current = session
        if current.interactiveSession == nil {
            do throws(NetworkFailure) {
                try await change(to: newPassword.passphrase, otherSessions: otherSessions, auth: nil, on: session.hosts.homeserver)
                return .changed
            } catch {
                guard case .interactiveAuthRequired(let challenge) = error else {
                    return try Self.outcome(of: error, session: current)
                }
                guard Self.offersReset(challenge, by: session.contact) else {
                    return .notOffered
                }
                current = current.continuing(challenge.session)
            }
        }
        do throws(NetworkFailure) {
            try await change(to: newPassword.passphrase, otherSessions: otherSessions, auth: current.auth, on: session.hosts.homeserver)
            return .changed
        } catch {
            guard case .interactiveAuthRequired(let challenge) = error else {
                return try Self.outcome(of: error, session: current)
            }
            guard Self.offersReset(challenge, by: session.contact) else {
                return .notOffered
            }
            return .awaitingValidation(current.continuing(challenge.session ?? current.interactiveSession))
        }
    }

    /// Sends one `POST /account/password` anonymously.
    private func change(to newPassword: Passphrase, otherSessions: OtherSessions, auth: UIAAuthData?, on homeserver: HomeserverURL)
        async throws(NetworkFailure)
    {
        let request = ChangePasswordRequest(newPassword: newPassword, logoutDevices: otherSessions.logoutDevices, auth: auth)
        _ = try await sender.send(
            ChangePassword(request: request), scope: .anonymous(homeserver),
            options: SendOptions(priority: .userInitiated, whenOffline: .failImmediately, trace: .random()))
    }

    /// Whether `challenge` has a flow Fabric can finish with the identity stage of `contact` alone.
    private static func offersReset(_ challenge: UIAChallenge, by contact: ResetContact) -> Bool {
        offers(challenge, stage: contact.stage)
    }

    /// Whether `challenge` has a flow Fabric can finish with `stage` alone. The set is that one stage rather than
    /// `SupportedAuthStages.fabric`, which holds both identity stages and the password: the reset can answer only the
    /// stage of the medium it validated, and the general set would accept the first flow it supports, an email flow
    /// for a phone reset or one that also needs the password the user forgot.
    static func offers(_ challenge: UIAChallenge, stage: AuthStageType) -> Bool {
        let supported = SupportedAuthStages(types: [stage], unknownStages: .unsupported)
        return UIAPlanner.chosenFlow(of: challenge, supported: supported) != nil
    }

    /// The outcome a failure other than a challenge stands for, or the failure itself when it is not the server's
    /// answer about the reset.
    private static func outcome(of failure: NetworkFailure, session: PasswordResetSession) throws(NetworkFailure)
        -> PasswordResetOutcome
    {
        switch failure {
        case .rejected(.threepidNotFound, _), .rejected(.threepidAuthFailed, _):
            return .contactNotFound
        case .rejected(.weakPassword, _):
            return .weakPassword
        case .rejected(.unauthorized, _):
            return .awaitingValidation(session)
        case .rejected(.missingToken, _), .rejected(.unrecognized, _), .rejected(.forbidden, _):
            return .notOffered
        default:
            throw failure
        }
    }
}

/// The address or number a reset link or code goes to.
package enum ResetContact: Sendable, Equatable {
    /// An email address on the account.
    case email(String)
    /// A phone number on the account.
    case phone(PhoneNumber)

    /// The identity stage that presents a validation of this medium.
    var stage: AuthStageType {
        switch self {
        case .email: .emailIdentity
        case .phone: .msisdn
        }
    }
}

/// What the user does before the reset can complete.
package enum ResetProof: Sendable, Equatable {
    /// Follow the link the server sent, then try the reset (no `submit_url`).
    case followLink
    /// Type the code the server sent, which Fabric submits (`submit_url`).
    case enterCode
}

/// A reset in progress: the validation session the token request opened and, after the first attempt, the
/// server's interactive-authentication session. Nothing of it is stored; the sheet holds it.
package struct PasswordResetSession: Sendable, Equatable {
    /// Where the link or code went.
    package let contact: ResetContact
    /// The validation session.
    package let validation: ThreePidValidation
    /// The hosts the code may be submitted to.
    package let hosts: ValidationHosts
    /// The server's interactive-authentication session, once an attempt learned it.
    package let interactiveSession: UIASessionID?
    /// The client secret and `send_attempt` the session's last token request went with, which a resend continues.
    package let send: ResetSend

    /// A session of `validation` for `contact`, opened by a token request with `send` (the validation's client secret
    /// and the first attempt when none is given).
    package init(
        contact: ResetContact, validation: ThreePidValidation, hosts: ValidationHosts, interactiveSession: UIASessionID?, send: ResetSend? = nil
    ) {
        self.contact = contact
        self.validation = validation
        self.hosts = hosts
        self.interactiveSession = interactiveSession
        self.send = send ?? ResetSend(clientSecret: validation.clientSecret, attempt: 1)
    }

    /// What the user does next: type a code when the server named a `submit_url`, otherwise follow the link.
    package var proof: ResetProof {
        validation.submitURL == nil ? .followLink : .enterCode
    }

    /// The same validation in the interactive-authentication session `interactive`.
    func continuing(_ interactive: UIASessionID?) -> PasswordResetSession {
        PasswordResetSession(contact: contact, validation: validation, hosts: hosts, interactiveSession: interactive, send: send)
    }

    /// The `auth` member answering the identity stage with this validation.
    var auth: UIAAuthData {
        let credentials = ThreePidCredentials(sid: validation.sid, clientSecret: validation.clientSecret)
        let stage: UIAStageSubmission =
            switch contact {
            case .email: .emailIdentity(credentials)
            case .phone: .msisdn(credentials)
            }
        return UIAAuthData(session: interactiveSession, stage: stage)
    }
}

/// The client secret and `send_attempt` a reset's token request goes with (`request_token_response.yaml`,
/// `email_requestToken`): the server keeps one validation session per client secret and sends a new message only when the
/// attempt is higher than the last, so the same pair again is a retry with no second message, and the same secret with
/// the next attempt is a resend that keeps the session and the earlier message good.
package struct ResetSend: Sendable, Equatable {
    /// The client secret.
    package let clientSecret: String
    /// The `send_attempt`, from 1.
    package let attempt: Int64

    /// The pair of these values.
    package init(clientSecret: String, attempt: Int64) {
        self.clientSecret = clientSecret
        self.attempt = attempt
    }

    /// A new session's: a fresh secret, attempt 1.
    package static func fresh() -> ResetSend {
        ResetSend(clientSecret: ClientSecret.random(), attempt: 1)
    }

    /// A resend's: the same secret, the next attempt (the same one at the largest value, which is never reached).
    package func next() -> ResetSend {
        let next = attempt.addingReportingOverflow(1)
        return ResetSend(clientSecret: clientSecret, attempt: next.overflow ? attempt : next.partialValue)
    }
}

/// How asking for a reset link or code ended.
package enum PasswordResetRequest: Sendable, Equatable {
    /// The server sent it; the session continues the reset.
    case sent(PasswordResetSession)
    /// No account has this address or number (`M_THREEPID_NOT_FOUND`).
    case contactNotFound
    /// The server refuses to send to it (`M_THREEPID_DENIED`; tuwunel, which sends no mail, answers this).
    case contactRefused
    /// The server does not reset passwords by this medium (`M_THREEPID_MEDIUM_NOT_SUPPORTED`, no route).
    case notOffered
}

/// How a reset attempt ended.
package enum PasswordResetOutcome: Sendable, Equatable {
    /// The password is changed. Nothing is signed in: the user signs in with the new password.
    case changed
    /// The server still wants the validation: the link was not followed or the code not submitted yet. The session
    /// is kept, so following the link and trying again needs no new token.
    case awaitingValidation(PasswordResetSession)
    /// The validated contact is no longer on any account (`M_THREEPID_NOT_FOUND`, `M_THREEPID_AUTH_FAILED`).
    case contactNotFound
    /// The server refuses the new password (`M_WEAK_PASSWORD`); the user picks another.
    case weakPassword
    /// The server does not let a signed-out user reset this way: no flow of the medium's stage alone, or it wants
    /// an access token (`M_MISSING_TOKEN`, `M_FORBIDDEN`, no route).
    case notOffered
}

/// The media the reset page asks for a contact by. Nothing a signed-out client may read says which media a server
/// resets by (the spec's only answer is the 401 of a password change, which Fabric never sends to find out), so the
/// sign-in page offers `.emailAndPhone` and the token request of the medium typed reports a server that does not
/// reset by it (`PasswordResetRequest.notOffered`).
package enum ResetMedia: Sendable, Equatable {
    /// Only an email address (`m.login.email.identity`).
    case email
    /// Only a phone number (`m.login.msisdn`).
    case phone
    /// Either.
    case emailAndPhone

    /// Whether the reset takes an email address.
    package var acceptsEmail: Bool {
        switch self {
        case .email, .emailAndPhone: true
        case .phone: false
        }
    }

    /// Whether the reset takes a phone number.
    package var acceptsPhone: Bool {
        switch self {
        case .phone, .emailAndPhone: true
        case .email: false
        }
    }
}
