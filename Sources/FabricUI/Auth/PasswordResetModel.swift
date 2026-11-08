internal import FabricAPI
package import FabricAccount
internal import FabricCore
internal import FabricPresentation

/// Where the "Forgot Password?" sheet stands (ES 1.4.3). Every running state ends in a waiting one, and every
/// failure lands in a waiting state with a notice, so the sheet never hangs on a spinner.
nonisolated package enum PasswordResetState: Sendable, Equatable {
    /// The user types the email address or phone number on the account, with why the last request did not go on.
    case askingContact(PasswordResetNotice?)
    /// The server is asked to send the link or code.
    case requesting
    /// The server sent a link to follow (an email, or a text message with no `submit_url`): the page says where it went,
    /// and the user follows it, then continues (DESIGN 3.22.8 step 2, "Check Your Email").
    case followingLink(PasswordResetSession)
    /// The server sent a code to submit (`submit_url`); the user types it.
    case enteringCode(PasswordResetSession, PasswordResetNotice?)
    /// The code is being submitted.
    case submittingCode(PasswordResetSession)
    /// The user chooses the new password: once they said they followed the link (`session.proof == .followLink`), or
    /// once the code was accepted.
    case choosingPassword(PasswordResetSession, PasswordResetNotice?)
    /// The new password is being set.
    case resetting(PasswordResetSession)
    /// The password is changed. Nothing is signed in: the user signs in with the new password.
    case changed
}

/// Why the last step of a reset did not go on, reduced to what the user can act on. A cancelled step has no notice.
nonisolated package enum PasswordResetNotice: Sendable, Equatable {
    /// The address or number field is empty.
    case contactEmpty
    /// The number's country is not a two-letter code (ISO 3166-1 alpha-2); nothing was sent.
    case countryUnusable
    /// No account has this address or number.
    case contactNotFound
    /// The server refuses to send to it.
    case contactRefused
    /// The server does not reset passwords this way.
    case notOffered
    /// The server still wants the validation: follow the link (or enter the code), then try again; the session is
    /// kept.
    case followTheLinkFirst
    /// The code field is empty or longer than the spec allows.
    case codeUnusable(ValidationCodeError)
    /// The code is not the one sent.
    case wrongCode
    /// The validation session ended; a new link or code must be asked for.
    case sessionExpired
    /// The server refuses more attempts for now.
    case tooManyAttempts
    /// The server asked for the code to go to a host it does not run; nothing was sent.
    case untrustedServer
    /// The new password field is empty.
    case passwordEmpty
    /// The new password misses these parts of the strength rule (`PasswordStrength`); nothing was sent.
    case passwordWeak(PasswordShortfall)
    /// The server refuses the new password, which met the strength rule, under its own policy (`M_WEAK_PASSWORD`).
    case weakPassword
    /// A request failed.
    case connection(ConnectionNotice)
}

/// The model of the "Forgot Password?" sheet of a signed-out user (ES 1.4.3; `PasswordReset` in FabricAccount):
/// the address or number, then the code the server texted or mailed when it asks for one, then the new password.
/// `SignInModel.makePasswordReset()` creates it for the methods screen of a server whose options offer the reset.
/// Like `SignInModel` it numbers its attempts: an answer of a step the user cancelled is discarded. It holds no
/// credential and signs nothing in.
///
/// ```swift
/// guard let reset = signIn.makePasswordReset() else { return }  // the server offers no reset
/// reset.request(email: "alice@example.org")
/// // ... .followingLink(session) once the link was sent; the user opens it, then continues
/// reset.continueAfterLink()
/// reset.reset(newPassword: typed, otherSessions: .signOut)
/// ```
package final class PasswordResetModel: StateModel<PasswordResetState> {
    /// The reset requests.
    private let backend: any SignInBackend
    /// The server's reset offer.
    private let offer: PasswordResetOffer
    /// The task root.
    private let tasks = ModelTasks()
    /// The number of the attempt that may still change the state; older attempts are stale.
    private var attempt = 0
    /// How many results were thrown away because their attempt was stale (tests and diagnostics).
    package private(set) var discardedResults = 0

    /// A sheet resetting through `backend` on the server of `offer`.
    package init(backend: any SignInBackend, offer: PasswordResetOffer) {
        self.backend = backend
        self.offer = offer
        super.init(.askingContact(nil))
        settles(on: tasks)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        tasks.count
    }

    /// The media the server resets by (the probe's answer, decision 15's gating fact): the page asks only for
    /// these, and a request by another medium is never sent.
    package var media: ResetMedia {
        offer.media
    }

    /// Asks the server to send a reset link or code to `address`; nothing happens on a server that does not reset
    /// by email.
    package func request(email address: String) {
        guard offer.media.acceptsEmail else {
            return
        }
        guard !address.isEmpty else {
            refuse(.contactEmpty)
            return
        }
        request(.email(address))
    }

    /// Asks the server to text a reset code to `number`, read as dialled from `country` (ISO 3166-1 alpha-2, the one
    /// `PhoneNumber` rule registration's phone stage uses too); nothing happens on a server that does not reset by
    /// phone. A number that cannot be sent (nothing typed, a country that is not two letters) names its problem and
    /// sends nothing.
    package func request(phone number: String, country: String) {
        guard offer.media.acceptsPhone else {
            return
        }
        let phone: PhoneNumber
        do throws(PhoneNumberError) {
            phone = try PhoneNumber(country: country, number: number)
        } catch {
            switch error {
            case .numberEmpty: refuse(.contactEmpty)
            case .countryNotTwoLetters: refuse(.countryUnusable)
            }
            return
        }
        request(.phone(phone))
    }

    /// Submits the code the user typed, exactly as typed.
    package func submit(code typed: String) {
        guard case .enteringCode(let session, _) = state else {
            return
        }
        let code: ValidationCode
        do throws(ValidationCodeError) {
            code = try ValidationCode(typed)
        } catch {
            move(to: .enteringCode(session, .codeUnusable(error)))
            return
        }
        let backend = backend
        run(.submittingCode(session), cancelled: .enteringCode(session, nil)) {
            do throws(NetworkFailure) {
                return Self.state(after: try await backend.submitPasswordResetCode(code, for: session), session: session)
            } catch {
                return .enteringCode(session, Self.notice(error))
            }
        }
    }

    /// The user followed the link the server sent and continues to the new password. The server checks the link only
    /// when the password is set: one not yet opened then shows `followTheLinkFirst` on the new-password page.
    package func continueAfterLink() {
        guard case .followingLink(let session) = state else {
            return
        }
        move(to: .choosingPassword(session, nil))
    }

    /// Sets the new password, keeping or signing out the account's other sessions (the spec's default signs them
    /// out). A password that misses the strength rule (`PasswordStrength`, as registration judges it) names what it
    /// misses and sends nothing.
    package func reset(newPassword typed: String, otherSessions: OtherSessions = .signOut) {
        guard case .choosingPassword(let session, _) = state else {
            return
        }
        guard !typed.isEmpty else {
            move(to: .choosingPassword(session, .passwordEmpty))
            return
        }
        let password: StrongPassword
        do throws(PasswordShortfall) {
            password = try StrongPassword(typed)
        } catch {
            move(to: .choosingPassword(session, .passwordWeak(error)))
            return
        }
        let backend = backend
        run(.resetting(session), cancelled: .choosingPassword(session, nil)) {
            do throws(NetworkFailure) {
                return Self.state(after: try await backend.resetPassword(session, to: password, otherSessions: otherSessions), session: session)
            } catch {
                return .choosingPassword(session, Self.notice(error))
            }
        }
    }

    /// Stops the running step and returns to the screen it started from.
    package func cancel() {
        let back: PasswordResetState
        switch state {
        case .requesting: back = .askingContact(nil)
        case .submittingCode(let session): back = .enteringCode(session, nil)
        case .resetting(let session): back = .choosingPassword(session, nil)
        case .askingContact, .followingLink, .enteringCode, .choosingPassword, .changed: return
        }
        attempt += 1
        tasks.cancelAll()
        move(to: back)
    }

    /// Drops the session and asks for the address or number again (another contact, or a new link or code).
    package func startOver() {
        attempt += 1
        tasks.cancelAll()
        move(to: .askingContact(nil))
    }

    /// Shows why the typed address or number was not sent, while the contact is asked for.
    private func refuse(_ notice: PasswordResetNotice) {
        guard case .askingContact = state else {
            return
        }
        move(to: .askingContact(notice))
    }

    /// Requests a link or code for `contact`.
    private func request(_ contact: ResetContact) {
        guard case .askingContact = state else {
            return
        }
        let backend = backend
        let hosts = offer.hosts
        run(.requesting, cancelled: .askingContact(nil)) {
            do throws(NetworkFailure) {
                return Self.state(after: try await backend.requestPasswordReset(contact, hosts: hosts))
            } catch {
                return .askingContact(Self.notice(error))
            }
        }
    }

    /// Moves to `working` and runs `operation` as the current attempt; its answer is applied only while the
    /// attempt is current.
    private func run(
        _ working: PasswordResetState, cancelled: PasswordResetState, _ operation: @escaping @Sendable () async -> PasswordResetState
    ) {
        attempt += 1
        let mine = attempt
        move(to: working)
        tasks.spawn { [weak self] in
            let next = await operation()
            self?.finished(next, attempt: mine)
        }
    }

    /// Applies an attempt's answer when the attempt is current.
    private func finished(_ next: PasswordResetState, attempt mine: Int) {
        guard mine == attempt else {
            discardedResults += 1
            return
        }
        move(to: next)
    }

    /// The screen after a token request.
    nonisolated private static func state(after request: PasswordResetRequest) -> PasswordResetState {
        switch request {
        case .sent(let session):
            switch session.proof {
            case .enterCode: .enteringCode(session, nil)
            case .followLink: .followingLink(session)
            }
        case .contactNotFound: .askingContact(.contactNotFound)
        case .contactRefused: .askingContact(.contactRefused)
        case .notOffered: .askingContact(.notOffered)
        }
    }

    /// The screen after a code submission.
    nonisolated private static func state(after submission: TokenSubmission, session: PasswordResetSession) -> PasswordResetState {
        switch submission {
        case .validated, .validatesByLink: .choosingPassword(session, nil)
        case .wrongCode: .enteringCode(session, .wrongCode)
        case .sessionExpired: .askingContact(.sessionExpired)
        case .tooManyAttempts: .enteringCode(session, .tooManyAttempts)
        case .untrustedSubmitURL: .askingContact(.untrustedServer)
        }
    }

    /// The screen after a reset attempt.
    nonisolated private static func state(after outcome: PasswordResetOutcome, session: PasswordResetSession) -> PasswordResetState {
        switch outcome {
        case .changed: .changed
        case .awaitingValidation(let kept): .choosingPassword(kept, .followTheLinkFirst)
        case .contactNotFound: .askingContact(.contactNotFound)
        case .weakPassword: .choosingPassword(session, .weakPassword)
        case .notOffered: .askingContact(.notOffered)
        }
    }

    /// The notice a failed request stands for.
    nonisolated private static func notice(_ failure: NetworkFailure) -> PasswordResetNotice {
        .connection(ConnectionNotice(failure))
    }
}
