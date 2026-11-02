package import FabricAPI
internal import FabricCore
internal import os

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

    /// The reset probe of the sign-in page (DESIGN 3.22): whether `homeserver` lets a signed-out user reset a
    /// password, and by which media. `POST /account/password` with only a fresh random `new_password`
    /// (`ResetProbePlaceholder`), no `auth` and no access token, which a UIA endpoint answers with a 401 and its
    /// flows and never carries out. Sent only for a page that shows the password method, after discovery; the sheet
    /// bounds it to 5 s and retries a temporary answer.
    package func probe(on homeserver: HomeserverURL, whenOffline: OfflineBehavior) async -> ResetProbeAnswer {
        let request = ChangePasswordRequest(newPassword: Passphrase(ResetProbePlaceholder.random()))
        do throws(NetworkFailure) {
            _ = try await sender.send(
                ChangePassword(request: request), scope: .anonymous(homeserver),
                options: SendOptions(priority: .userInitiated, whenOffline: whenOffline, trace: .random()))
        } catch {
            return ResetProbeAnswer(error)
        }
        Log.identity.error("reset probe answered 2xx without auth; no reset link is drawn")
        return .notOffered
    }

    /// Asks the homeserver of `hosts` to send a reset link or code to `contact`
    /// (`POST /account/password/{email,msisdn}/requestToken`). The server's refusals of the contact are outcomes;
    /// every other failure is thrown.
    package func request(_ contact: ResetContact, hosts: ValidationHosts) async throws(NetworkFailure) -> PasswordResetRequest {
        let validation: ThreePidValidation
        do throws(NetworkFailure) {
            switch contact {
            case .email(let address):
                validation = try await tokens.passwordResetEmail(address, at: hosts.homeserver, trace: .random())
            case .phone(let number):
                validation = try await tokens.passwordResetPhone(number, at: hosts.homeserver, trace: .random())
            }
        } catch {
            switch error {
            case .rejected(.threepidNotFound, _): return .contactNotFound
            case .rejected(.threepidDenied, _): return .contactRefused
            case .rejected(.threepidMediumNotSupported, _), .rejected(.unrecognized, _): return .notOffered
            default: throw error
            }
        }
        return .sent(PasswordResetSession(contact: contact, validation: validation, hosts: hosts, interactiveSession: nil))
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

    /// A session of `validation` for `contact`.
    package init(contact: ResetContact, validation: ThreePidValidation, hosts: ValidationHosts, interactiveSession: UIASessionID?) {
        self.contact = contact
        self.validation = validation
        self.hosts = hosts
        self.interactiveSession = interactiveSession
    }

    /// What the user does next: type a code when the server named a `submit_url`, otherwise follow the link.
    package var proof: ResetProof {
        validation.submitURL == nil ? .followLink : .enterCode
    }

    /// The same validation in the interactive-authentication session `interactive`.
    func continuing(_ interactive: UIASessionID?) -> PasswordResetSession {
        PasswordResetSession(contact: contact, validation: validation, hosts: hosts, interactiveSession: interactive)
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
