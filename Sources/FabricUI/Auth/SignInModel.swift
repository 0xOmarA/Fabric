package import FabricAPI
package import FabricAccount
internal import FabricCore
internal import FabricPresentation

/// The model of the sign-in sheet (ES 1.4.3): discovery, then password, single sign-on, OAuth and the device grant,
/// then the account's creation. Every method starts at most one task, owned by the model's `ModelTasks`, and a
/// failure that arrives after the user cancelled or started something else is discarded. A session the server
/// issued is never discarded: the user cannot cancel once it exists, and one that arrives late still gets its
/// account, because dropping the tokens would leave an orphan device on the server.
///
/// ```swift
/// let model = SignInModel(backend: flows, accounts: creation, deviceName: "Fabric")
/// model.submitServer("example.org")
/// // ... the sheet shows model.state until .signedIn(account)
/// ```
package final class SignInModel: StateModel<SignInState> {
    /// Discovery and the sign-in methods.
    private let backend: any SignInBackend
    /// Creates the account of a session.
    private let accounts: any AccountCompleting
    /// The device name the server shows in the user's session list.
    private let deviceName: String?
    /// The task root.
    private let tasks = ModelTasks()
    /// The account creations of issued sessions; separate from `tasks` so cancelling an attempt never interrupts one.
    private let creations = ModelTasks()
    /// The number of the attempt that may still change the state; older attempts are stale.
    private var attempt = 0
    /// How many results were thrown away because their attempt was stale (tests and diagnostics).
    package private(set) var discardedResults = 0

    /// A sheet signing in through `backend`, creating accounts through `accounts`.
    package init(backend: any SignInBackend, accounts: any AccountCompleting, deviceName: String?) {
        self.backend = backend
        self.accounts = accounts
        self.deviceName = deviceName
        super.init(.askingServer(nil))
        settles(on: tasks)
        settles(on: creations)
    }

    /// The number of tasks still running (tests and diagnostics): zero means every started attempt, stale ones
    /// and account creations included, has ended.
    package var runningTasks: Int {
        tasks.count + creations.count
    }

    /// Looks up the server the user typed (or confirms a corrected address after `.confirmingServer`).
    package func submitServer(_ text: String) {
        let input: DiscoveryInput
        do throws(ServerEntryError) {
            input = try ServerEntry.discoveryInput(from: text)
        } catch {
            move(to: .askingServer(.entry(error)))
            return
        }
        let mine = beginAttempt()
        move(to: .discovering)
        let backend = backend
        tasks.spawn { [weak self] in
            let outcome = await backend.discover(input)
            self?.discovered(outcome, attempt: mine)
        }
    }

    /// Signs in with a user name or ID and a password. Does nothing where the options offer no password method, so a
    /// server that prefers OAuth never gets a legacy `POST /login` (spec v1.18 "OAuth 2.0 aware clients").
    package func signIn(user: String, password: String) {
        guard let options = currentOptions, options.password else {
            return
        }
        let backend = backend
        let deviceName = deviceName
        let credentials = Passphrase(password)
        run(.password, options: options) {
            do throws(SignInFailure) {
                return .granted(.member(try await backend.signIn(user: .user(user), password: credentials, on: options.homeserver, deviceName: deviceName)))
            } catch {
                return .failed(SignInNotice(error))
            }
        }
    }

    /// Continues as a guest on the chosen server (ES 1.4.7): a guest registration, then a stored guest account whose
    /// typed `name` (none when empty) its creation transaction queues as the first profile edit. Does nothing on a server
    /// whose options offer no guest sign-in, so no `kind=guest` request is sent there (EI 1.36).
    package func continueAsGuest(name: String) {
        guard let options = currentOptions, options.guest else {
            return
        }
        let backend = backend
        let deviceName = deviceName
        let typed: GuestName = name.allSatisfy(\.isWhitespace) ? .serverDefault : .typed(UserText(name))
        run(.guest, options: options) {
            do throws(SignInFailure) {
                return .granted(.guest(try await backend.signInAsGuest(on: options.homeserver, deviceName: deviceName), typed))
            } catch {
                return .failed(SignInNotice(error))
            }
        }
    }

    /// Signs in through the homeserver's single sign-on. Does nothing for a choice the options do not offer.
    package func signIn(singleSignOn choice: SingleSignOnChoice) {
        guard let options = currentOptions, options.singleSignOn.contains(choice) else {
            return
        }
        let backend = backend
        let deviceName = deviceName
        run(.singleSignOn, options: options) {
            do throws(SignInFailure) {
                return .granted(
                    .member(
                        try await backend.signInWithSSO(
                            on: options.homeserver, provider: choice.provider, intent: .signIn, deviceName: deviceName)))
            } catch {
                return .failed(SignInNotice(error))
            }
        }
    }

    /// Signs in at the OAuth authorisation server, or creates an account there. Sign-up does nothing unless it is the
    /// options' way to create an account.
    package func signInWithOAuth(_ intent: AuthorizationIntent) {
        guard let options = currentOptions, let offer = options.oauth else {
            return
        }
        if case .signUp = intent, options.accountCreation != .oauth {
            return
        }
        let backend = backend
        run(.oauth(intent), options: options) {
            do throws(OAuthFailure) {
                return .granted(.member(try await backend.signInWithOAuth(metadata: offer.metadata, on: options.homeserver, intent: intent)))
            } catch {
                return .failed(SignInNotice(error))
            }
        }
    }

    /// Starts "Sign in with another device": shows the code and the QR image while the grant is polled.
    package func signInWithAnotherDevice() {
        guard let options = currentOptions, let offer = options.oauth, offer.signsInWithAnotherDevice else {
            return
        }
        let backend = backend
        let mine = attempt + 1
        let presenter = GrantPresentation(model: self, attempt: mine, options: options)
        run(.deviceGrant, options: options) {
            do throws(OAuthFailure) {
                return .granted(.member(try await backend.signInWithDeviceGrant(metadata: offer.metadata, on: options.homeserver, presenter: presenter)))
            } catch {
                return .failed(SignInNotice(error))
            }
        }
    }

    /// Stops whatever runs and returns to the last screen the user chose from: the methods, or the server field.
    /// Once the server issued a session the account is being created and nothing is left to stop, so this does
    /// nothing then.
    package func cancel() {
        if case .working(_, .creatingAccount) = state {
            return
        }
        _ = beginAttempt()
        tasks.cancelAll()
        switch state {
        case .discovering, .confirmingServer:
            move(to: .askingServer(nil))
        case .working(let options, _), .showingDeviceGrant(let options, _):
            move(to: .choosing(options, nil))
        case .askingServer, .choosing, .registrationRequested, .signedIn:
            break
        }
    }

    /// Hands over to the legacy registration form, only where it is the options' way to create an account: never on a
    /// server whose `m.login.sso` prefers OAuth, where `POST /register` must not be used (spec v1.18, EI S14).
    package func requestRegistration() {
        guard case .choosing(let options, _) = state, options.accountCreation == .legacyRegistration else {
            return
        }
        move(to: .registrationRequested(options))
    }

    /// Returns from the registration form to the methods.
    package func returnFromRegistration() {
        guard case .registrationRequested(let options) = state else {
            return
        }
        move(to: .choosing(options, nil))
    }

    /// Goes back from the methods to the server field.
    package func chooseAnotherServer() {
        guard case .choosing = state else {
            return
        }
        move(to: .askingServer(nil))
    }

    /// The options of the screen the user is on, when it offers methods.
    private var currentOptions: SignInOptions? {
        if case .choosing(let options, _) = state {
            return options
        }
        return nil
    }

    /// Starts a new attempt number; every older attempt becomes stale.
    private func beginAttempt() -> Int {
        attempt += 1
        return attempt
    }

    /// Applies discovery's answer when its attempt is current.
    private func discovered(_ outcome: DiscoveryOutcome, attempt mine: Int) {
        guard mine == attempt else {
            discardedResults += 1
            return
        }
        switch outcome {
        case .ready(let profile):
            let options = SignInOptions(profile)
            move(to: options.offersAnything ? .choosing(options, nil) : .askingServer(.discovery(.noSignInMethods)))
        case .prompt(let problem):
            move(to: .confirmingServer(problem))
        case .failed(let problem):
            move(to: .askingServer(.discovery(problem)))
        }
    }

    /// Starts `operation` as the current attempt of `work`.
    private func run(_ work: SignInWork, options: SignInOptions, _ operation: @escaping @Sendable () async -> SessionResult) {
        let mine = beginAttempt()
        move(to: .working(options, work))
        tasks.spawn { [weak self] in
            let result = await operation()
            self?.finished(result, options: options, attempt: mine)
        }
    }

    /// Applies the end of an attempt: a notice on the methods screen, or the account's creation.
    private func finished(_ result: SessionResult, options: SignInOptions, attempt mine: Int) {
        switch result {
        case .failed(let notice):
            guard mine == attempt else {
                discardedResults += 1
                return
            }
            move(to: .choosing(options, notice))
        case .granted(let grant):
            if mine == attempt {
                move(to: .working(options, .creatingAccount))
            }
            creations.spawn { [weak self] in
                await self?.createAccount(for: grant, options: options, attempt: mine)
            }
        }
    }

    /// Creates the account of an issued session. The result is shown when its attempt is current; a session that
    /// arrived after the user left that attempt still becomes an account, and then ends whatever else is running,
    /// because the account is active whatever the sheet shows.
    private func createAccount(for grant: AccountGrant, options: SignInOptions, attempt mine: Int) async {
        do throws(AccountCreationFailure) {
            let account = try await accounts.complete(grant)
            if mine != attempt {
                _ = beginAttempt()
                tasks.cancelAll()
            }
            move(to: .signedIn(account))
        } catch {
            guard mine == attempt else {
                discardedResults += 1
                return
            }
            move(to: .choosing(options, .accountNotCreated(error)))
        }
    }

    /// Shows the device grant's prompt, when its attempt is current.
    fileprivate func presentGrant(_ prompt: DeviceGrantPrompt, options: SignInOptions, attempt mine: Int) {
        guard mine == attempt else {
            return
        }
        move(to: .showingDeviceGrant(options, prompt))
    }
}

/// How an attempt's network part ended.
private enum SessionResult: Sendable {
    /// The server issued a session (a member's, or a guest's with its typed name).
    case granted(AccountGrant)
    /// It did not; the notice, absent when the user cancelled.
    case failed(SignInNotice?)
}

/// Passes the device grant's prompt to the model, which shows it while polling continues.
@MainActor
private final class GrantPresentation: DeviceGrantPresenter {
    /// The model; weak so a closed sheet frees it.
    private weak let model: SignInModel?
    /// The attempt that asked.
    private let attempt: Int
    /// The methods screen the grant started from.
    private let options: SignInOptions

    /// A presenter for the model's attempt.
    init(model: SignInModel, attempt: Int, options: SignInOptions) {
        self.model = model
        self.attempt = attempt
        self.options = options
    }

    /// Shows `prompt` on the main actor.
    nonisolated func show(_ prompt: DeviceGrantPrompt) async {
        await present(prompt)
    }

    /// Hands the prompt to the model.
    @MainActor
    private func present(_ prompt: DeviceGrantPrompt) {
        model?.presentGrant(prompt, options: options, attempt: attempt)
    }
}
