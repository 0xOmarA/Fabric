package import FabricAPI
package import FabricAccount
package import FabricCore
internal import FabricPresentation
internal import Foundation

/// Where the legacy registration form stands (ES 1.4.3 "Registration").
nonisolated package enum RegistrationFormState: Sendable, Equatable {
    /// The form is shown, with why the last submission did not go on.
    case filling(RegistrationProblem?)
    /// The server is asked whether the name is free.
    case checkingName
    /// The registration runs, its user stages answered by the sheet.
    case registering
    /// The server issued a session and the account is being created; there is nothing left to cancel.
    case creatingAccount
    /// The account exists.
    case completed(AccountKey)
}

/// Why a registration submission did not go on.
nonisolated package enum RegistrationProblem: Sendable, Equatable {
    /// The name field is empty.
    case nameEmpty
    /// The password field is empty.
    case passwordEmpty
    /// The password misses these requirements of the strength rule (`PasswordStrength`); nothing was sent. A server
    /// whose own policy refuses a password that meets them answers `M_WEAK_PASSWORD`, shown as
    /// `failed(.weakPassword)`.
    case passwordWeak(PasswordShortfall)
    /// The confirmation differs from the password.
    case passwordsDiffer
    /// The server says the name is taken (`M_USER_IN_USE`).
    case nameTaken
    /// The server says the name is not allowed (`M_INVALID_USERNAME`).
    case nameInvalid
    /// The availability check failed for another reason.
    case connection(ConnectionNotice)
    /// The registration ended without an account.
    case failed(SignInNotice)
}

/// A field of the legacy registration form that a submission can find empty.
nonisolated package enum RegistrationField: Sendable, Equatable {
    /// The user name.
    case name
    /// The password.
    case password
}

/// The model of the legacy registration form: local checks first (the password's strength among them, so a weak password
/// sends nothing), then the availability check, then `POST /register`
/// through the UIA engine with the `UIAStageModel` as its responder (each registration token checked against the
/// server's validity endpoint before it is sent, ES 4.1 `registration_tokens.yaml`), then the account's creation. OAuth servers
/// create accounts in the browser (`SignInModel.signInWithOAuth(.signUp)`), so this form is only for legacy servers.
/// Like `SignInModel` it numbers its attempts: a failure or answer of an attempt the user cancelled is discarded,
/// while a session the server issued is never dropped: it gets its account, because dropping the tokens would leave
/// an orphan device on the server.
///
/// ```swift
/// let model = RegistrationModel(backend: flows, accounts: creation, hosts: options.validationHosts, stages: sheet, deviceName: "Fabric")
/// model.register(username: "ada", password: "Correct-Horse-9", confirmation: "Correct-Horse-9")
/// ```
package final class RegistrationModel: StateModel<RegistrationFormState> {
    /// Registration and the availability check.
    private let backend: any SignInBackend
    /// Creates the account of a session.
    private let accounts: any AccountCompleting
    /// The server being registered on and the hosts a phone stage's code may go to (`SignInOptions.validationHosts`).
    private let hosts: ValidationHosts
    /// The sheet that answers the user stages.
    package let stages: UIAStageModel
    /// The device name the server shows in the session list.
    private let deviceName: String?
    /// The task root.
    private let tasks = ModelTasks()
    /// The account creations of issued sessions; separate from `tasks` so cancelling never interrupts one.
    private let creations = ModelTasks()
    /// The number of the attempt that may still change the state; older attempts are stale.
    private var attempt = 0
    /// How many results were thrown away because their attempt was stale (tests and diagnostics).
    package private(set) var discardedResults = 0

    /// A form registering on the homeserver of `hosts`.
    package init(
        backend: any SignInBackend, accounts: any AccountCompleting, hosts: ValidationHosts, stages: UIAStageModel, deviceName: String?
    ) {
        self.backend = backend
        self.accounts = accounts
        self.hosts = hosts
        self.stages = stages
        self.deviceName = deviceName
        super.init(.filling(nil))
        settles(on: tasks)
        settles(on: creations)
    }

    /// The number of tasks still running (tests and diagnostics): zero means every started attempt, stale ones
    /// and account creations included, has ended.
    package var runningTasks: Int {
        tasks.count + creations.count
    }

    /// Submits the form.
    package func register(username: String, password: String, confirmation: String) {
        guard case .filling = state else {
            return
        }
        let secret: StrongPassword
        switch Self.checked(username: username, password: password, confirmation: confirmation) {
        case .problem(let problem):
            move(to: .filling(problem))
            return
        case .ready(let password):
            secret = password
        }
        attempt += 1
        let mine = attempt
        move(to: .checkingName)
        let backend = backend
        let hosts = hosts
        let deviceName = deviceName
        let stages = stages
        tasks.spawn { [weak self] in
            let problem = await Self.availability(of: username, on: hosts.homeserver, backend: backend)
            guard let self, self.proceeds(after: problem, attempt: mine) else {
                return
            }
            let result = await Self.registered(username, secret, on: hosts, deviceName: deviceName, stages: stages, backend: backend)
            self.finished(result, attempt: mine)
        }
    }

    /// The user typed into `field`: the refusal that asked for it to be filled goes, as the sign-in page's empty-field
    /// refusals go on the next edit (DESIGN 3.22.6). Every other problem stays until the next submission.
    package func edited(_ field: RegistrationField) {
        switch (state, field) {
        case (.filling(.nameEmpty?), .name), (.filling(.passwordEmpty?), .password):
            move(to: .filling(nil))
        default:
            return
        }
    }

    /// Leaves the form: the exchange in progress is cancelled and the form is shown again. Once the server issued a
    /// session the account is being created and nothing is left to cancel, so this does nothing then.
    package func cancel() {
        switch state {
        case .creatingAccount, .completed:
            return
        case .filling, .checkingName, .registering:
            attempt += 1
            tasks.cancelAll()
            stages.cancel()
            move(to: .filling(nil))
        }
    }

    /// Applies the availability check's answer when its attempt is current; true when the registration goes on.
    private func proceeds(after problem: RegistrationProblem?, attempt mine: Int) -> Bool {
        guard mine == attempt else {
            discardedResults += 1
            return false
        }
        if let problem {
            move(to: .filling(problem))
            return false
        }
        move(to: .registering)
        return true
    }

    /// The local verdict on a submission: its first problem in the order the form shows them (name, empty password,
    /// weak password, differing confirmation), or the strong password to send.
    private static func checked(username: String, password: String, confirmation: String) -> RegistrationCheck {
        if username.trimmingCharacters(in: .whitespaces).isEmpty {
            return .problem(.nameEmpty)
        }
        if password.isEmpty {
            return .problem(.passwordEmpty)
        }
        let strong: StrongPassword
        do throws(PasswordShortfall) {
            strong = try StrongPassword(password)
        } catch {
            return .problem(.passwordWeak(error))
        }
        return password == confirmation ? .ready(strong) : .problem(.passwordsDiffer)
    }

    /// The server's verdict on a name: a problem, or none when it is free.
    private static func availability(of username: String, on homeserver: HomeserverURL, backend: any SignInBackend) async -> RegistrationProblem? {
        do throws(NetworkFailure) {
            _ = try await backend.usernameIsAvailable(username, on: homeserver)
            return nil
        } catch {
            switch error {
            case .rejected(.userInUse, _): return .nameTaken
            case .rejected(.invalidUsername, _): return .nameInvalid
            case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected,
                .protocolViolation, .cancelled, .localFault:
                return .connection(ConnectionNotice(error))
            }
        }
    }

    /// Registers and returns the session or the problem.
    private static func registered(
        _ username: String, _ password: StrongPassword, on hosts: ValidationHosts, deviceName: String?, stages: UIAStageModel,
        backend: any SignInBackend
    ) async -> RegistrationResult {
        do throws(SignInFailure) {
            return .session(
                try await backend.register(
                    username: username, password: password, on: hosts, deviceName: deviceName,
                    responder: CheckedRegistrationStages(stages: stages, backend: backend, homeserver: hosts.homeserver)))
        } catch {
            return .failed(SignInNotice(error))
        }
    }

    /// Applies the end of the registration request: the problem when its attempt is current, or the account's creation.
    private func finished(_ result: RegistrationResult, attempt mine: Int) {
        switch result {
        case .failed(let notice):
            guard mine == attempt else {
                discardedResults += 1
                return
            }
            move(to: .filling(notice.map(RegistrationProblem.failed)))
        case .session(let session):
            if mine == attempt {
                move(to: .creatingAccount)
            }
            creations.spawn { [weak self] in
                await self?.createAccount(for: session, attempt: mine)
            }
        }
    }

    /// Creates the account of an issued session. The result is shown when its attempt is current; a session that
    /// arrived after the user left that attempt still becomes an account, and then ends whatever else is running,
    /// because the account is active whatever the form shows.
    private func createAccount(for session: SignedInSession, attempt mine: Int) async {
        do throws(AccountCreationFailure) {
            let account = try await accounts.complete(.member(session))
            if mine != attempt {
                attempt += 1
                tasks.cancelAll()
                stages.cancel()
            }
            move(to: .completed(account))
        } catch {
            guard mine == attempt else {
                discardedResults += 1
                return
            }
            move(to: .filling(.failed(.accountNotCreated(error))))
        }
    }
}

/// What the local checks made of a submission.
private enum RegistrationCheck {
    /// The form shows this problem and sends nothing.
    case problem(RegistrationProblem)
    /// Everything holds; the registration may go on with this password.
    case ready(StrongPassword)
}

/// How the registration request ended.
private enum RegistrationResult: Sendable {
    /// The server issued a session.
    case session(SignedInSession)
    /// It did not; the notice, absent when the user cancelled.
    case failed(SignInNotice?)
}

/// The responder of a legacy registration: the stage sheet, with every registration token the user types checked
/// against `GET /register/m.login.registration_token/validity` before it goes to the server (ES 4.1, EI 1.9). A token
/// the server calls invalid is asked for again at once with the rejection shown, without spending a UIA attempt on it;
/// when the check itself fails (offline, rate limited, a server without the endpoint) the token is sent anyway, because
/// the registration request's own stage is the authority and the check is only an early warning.
nonisolated private struct CheckedRegistrationStages: UIAResponder {
    /// The sheet the user answers in.
    let stages: UIAStageModel
    /// The server checks.
    let backend: any SignInBackend
    /// The server being registered on.
    let homeserver: HomeserverURL

    /// Asks the sheet, and asks again while the answer is a registration token the server calls invalid.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        var asked = request
        while true {
            let answer = await stages.responder(for: .registration).respond(to: asked)
            guard case .registrationToken(let token) = answer, await verdict(on: token) == .invalid else {
                return answer
            }
            asked = UIAStageRequest(session: request.session, step: request.step, previousAttempt: .rejected(.forbidden))
        }
    }

    /// What the validity endpoint says about `token`.
    private func verdict(on token: String) async -> RegistrationTokenVerdict {
        do throws(NetworkFailure) {
            return try await backend.registrationTokenIsValid(token, on: homeserver) ? .valid : .invalid
        } catch {
            return .unchecked
        }
    }
}

/// What the validity check said about a registration token.
nonisolated private enum RegistrationTokenVerdict: Sendable, Equatable {
    /// The server would accept it.
    case valid
    /// The server would refuse it.
    case invalid
    /// The check failed; the registration request decides.
    case unchecked
}
