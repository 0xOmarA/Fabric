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
    /// and the user follows it, then continues (DESIGN 3.22.8 step 2, "Check Your Email"); with why the last step here did
    /// not go on, or that an earlier email no longer works.
    case followingLink(PasswordResetSession, PasswordResetNotice?)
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
    /// A new validation session replaced one whose email or code was already sent (the address or number changed): the
    /// earlier message no longer works, and the page says so.
    case earlierNoLongerWorks
    /// The answer to the password change was lost after the request left: the password may already be changed (and the
    /// other sessions signed out). The page says so and offers to sign in with the new password.
    case answerLost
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
    /// The last token request on this server of the sign-in sheet that opened this one, shared by every reset sheet it
    /// opens there (`PasswordResetRequests`).
    private let requests: PasswordResetRequests

    /// The contact of the last token request, the client secret and attempt it went with, and whether the server sent
    /// its message: a request for the same contact again keeps the session (the same pair after a failure, a retry the
    /// server answers without a second message; the next attempt after a send, a resend), so an earlier email or code
    /// stays good (audit once-and-order-3, N-2), also from a reset sheet opened again.
    private var earlier: EarlierRequest? {
        get { requests.earlier }
        set { requests.earlier = newValue }
    }

    /// A sheet resetting through `backend` on the server of `offer`, continuing the token requests in `requests`.
    package init(backend: any SignInBackend, offer: PasswordResetOffer, requests: PasswordResetRequests = PasswordResetRequests()) {
        self.backend = backend
        self.offer = offer
        self.requests = requests
        super.init(.askingContact(nil))
        settles(on: tasks)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        tasks.count
    }

    /// The media the page asks for (`ResetMedia`): a request by another medium is never sent.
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
        guard case .followingLink(let session, _) = state else {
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
            } catch .outcomeUnknown {
                return .choosingPassword(session, .answerLost)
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

    /// Resend Email and Resend Code: asks the server for another message of the session on screen, with the same client
    /// secret and the next attempt, so the session and the earlier message stay good; the page it was asked from comes
    /// back with the session the server answered, or with why it did not.
    package func resend() {
        let session: PasswordResetSession
        let back: PasswordResetState
        switch state {
        case .followingLink(let shown, _):
            session = shown
            back = .followingLink(shown, nil)
        case .enteringCode(let shown, _):
            session = shown
            back = .enteringCode(shown, nil)
        case .askingContact, .requesting, .submittingCode, .choosingPassword, .resetting, .changed:
            return
        }
        earlier = EarlierRequest(contact: session.contact, send: session.send.next(), sent: false)
        let backend = backend
        run(.requesting, cancelled: back) {
            do throws(NetworkFailure) {
                return Self.state(after: try await backend.resendPasswordReset(session), replacing: false)
            } catch {
                switch back {
                case .enteringCode: return .enteringCode(session, Self.notice(error))
                default: return .followingLink(session, Self.notice(error))
                }
            }
        }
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

    /// Requests a link or code for `contact`: for the contact of the last request with its client secret (the same
    /// attempt when that request was not answered, a retry that sends no second message; the next one after it was sent),
    /// for another contact with a fresh secret, whose page then says that the earlier message no longer works.
    private func request(_ contact: ResetContact) {
        guard case .askingContact = state else {
            return
        }
        let send: ResetSend
        let replacing: Bool
        if let earlier, earlier.contact == contact {
            send = earlier.sent ? earlier.send.next() : earlier.send
            replacing = false
        } else {
            send = .fresh()
            replacing = earlier?.sent == true
        }
        earlier = EarlierRequest(contact: contact, send: send, sent: false)
        let backend = backend
        let hosts = offer.hosts
        run(.requesting, cancelled: .askingContact(nil)) {
            do throws(NetworkFailure) {
                return Self.state(after: try await backend.requestPasswordReset(contact, hosts: hosts, send: send), replacing: replacing)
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
        switch next {
        case .followingLink(let session, _), .enteringCode(let session, _):
            let sent = earlier.flatMap { $0.contact == session.contact ? $0.send : nil } ?? session.send
            earlier = EarlierRequest(contact: session.contact, send: sent, sent: true)
        default:
            break
        }
        move(to: next)
    }

    /// The screen after a token request; `replacing` says the new session replaced one whose message was sent.
    nonisolated private static func state(after request: PasswordResetRequest, replacing: Bool) -> PasswordResetState {
        let notice: PasswordResetNotice? = replacing ? .earlierNoLongerWorks : nil
        return switch request {
        case .sent(let session):
            switch session.proof {
            case .enterCode: .enteringCode(session, notice)
            case .followLink: .followingLink(session, notice)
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

/// The last token request of a sign-in sheet's password resets on one server, which every reset sheet that sign-in sheet
/// opens there continues: Forgot Password? pressed again after an email was sent asks for the same address with the same
/// client secret and the next attempt, so the email already sent stays good and no second session is opened that the
/// first email's link would not finish; another address's page says that the earlier email no longer works (review of
/// build 11, finding 3).
@MainActor
package final class PasswordResetRequests {
    /// The last request, none before the first.
    fileprivate var earlier: EarlierRequest?

    /// Requests that have sent nothing yet.
    package init() {}
}

/// The last token request of a reset sheet: its contact, the client secret and attempt it went with, and whether the
/// server sent its message.
private struct EarlierRequest: Sendable {
    /// The address or number.
    let contact: ResetContact
    /// The client secret and attempt.
    let send: ResetSend
    /// Whether the server answered that it sent the message.
    let sent: Bool
}
