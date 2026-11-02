package import FabricAPI
package import FabricAccount
package import FabricCore
internal import FabricPresentation
internal import Foundation

/// The model of the sign-in sheet (ES 1.4.3): discovery, then password, single sign-on, OAuth, the device grant or a
/// code from another signed-in device, then the account's creation. Every method starts at most one task, owned by
/// the model's `ModelTasks`, and a failure that arrives after the user cancelled or started something else is
/// discarded. A session the server issued is never discarded: the user cannot cancel once it exists, and one that
/// arrives late still gets its account, because dropping the tokens would leave an orphan device on the server.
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
    /// Measures the reset probe's 5 s and the delays before it is sent again: the continuous clock of the sheet's time
    /// source (backbone 3.7, CR-W13-41).
    private let clock: OpenedClock
    /// The tracked tasks of the sheet's time source, which the reset probe runs as, so a test that moves a manual clock
    /// past a delay reads the probe's next state when `advance` returns.
    private let activity: Activity
    /// The reset probe's retries; separate from `tasks` so a sign-in attempt, or cancelling one, never stops them.
    private let probes = ModelTasks()
    /// The number of the methods page whose reset probe may still change it; a new look-up makes older ones stale.
    private var probeRound = 0
    /// The methods page as the reset probe last left it, which every state showing that server's methods shows.
    private var methods: SignInOptions?
    /// The definitive reset probe answer of each server, kept while the sheet is open so going back and continuing
    /// with the same server sends no second probe (DESIGN 3.22).
    private var resetVerdicts: [HomeserverURL: ResetProbeAnswer] = [:]

    /// A sheet signing in through `backend`, creating accounts through `accounts`, timing the reset probe on the
    /// continuous clock of `time`, which has no default so every composition says whose time the probe's waits run on
    /// (docs/TESTING.md 2, "Clock").
    package init(backend: any SignInBackend, accounts: any AccountCompleting, deviceName: String?, time: TimeSource) {
        self.backend = backend
        self.accounts = accounts
        self.deviceName = deviceName
        clock = .continuous(of: time)
        activity = time.activity
        super.init(.askingServer(nil))
        settles(on: tasks)
        settles(on: creations)
    }

    /// The number of tasks still running (tests and diagnostics): zero means every started attempt, stale ones,
    /// account creations and reset probe retries included, has ended.
    package var runningTasks: Int {
        tasks.count + creations.count + probes.count
    }

    /// Looks up the server the user typed (or confirms a corrected address after `.confirmingServer`).
    package func submitServer(_ text: String) {
        let input: DiscoveryInput
        do throws(ServerEntryError) {
            input = try ServerEntry.discoveryInput(from: text)
        } catch {
            show(.askingServer(.entry(error)))
            return
        }
        let mine = beginAttempt()
        leaveMethods()
        show(.discovering)
        let backend = backend
        tasks.spawn { [weak self] in
            let outcome = await backend.discover(input)
            self?.discovered(outcome, attempt: mine)
        }
    }

    /// Signs in with a password and what the user typed in the name field: a user name or Matrix ID, or an email
    /// address or phone number bound to the account, which `SignInIdentifier` tells apart. Does nothing where the
    /// options offer no password method, so a server that prefers OAuth never gets a legacy `POST /login` (spec v1.18
    /// "OAuth 2.0 aware clients").
    package func signIn(user: String, password: String) {
        guard let options = currentOptions, options.password else {
            return
        }
        let backend = backend
        let deviceName = deviceName
        let credentials = Passphrase(password)
        let identifier = SignInIdentifier.identifier(for: user)
        run(.password, options: options) {
            do throws(SignInFailure) {
                return .granted(.member(try await backend.signIn(user: identifier, password: credentials, on: options.homeserver, deviceName: deviceName)))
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

    /// Signs in with a code generated on another signed-in device (`m.login.token`, `login_token.yaml`), when the server's
    /// token flow says it takes such codes (`SignInOptions.acceptsSignInCode`); otherwise, or for an empty code, nothing is
    /// sent. Spaces and line breaks around a pasted code are dropped. A code the server refuses ends as
    /// `signInCodeRejected`, since a used or expired code is the likely cause, not a password.
    package func signIn(code: String) {
        guard let options = currentOptions, options.acceptsSignInCode else {
            return
        }
        let token = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            return
        }
        let backend = backend
        let deviceName = deviceName
        run(.signInCode, options: options) {
            do throws(SignInFailure) {
                return .granted(.member(try await backend.signIn(loginToken: token, on: options.homeserver, deviceName: deviceName)))
            } catch .wrongCredentials {
                return .failed(.signInCodeRejected)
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
            leaveMethods()
            show(.askingServer(nil))
        case .working(let options, _), .showingDeviceGrant(let options, _):
            show(.choosing(options, nil))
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
        show(.registrationRequested(options))
    }

    /// Returns from the registration form to the methods.
    package func returnFromRegistration() {
        guard case .registrationRequested(let options) = state else {
            return
        }
        show(.choosing(options, nil))
    }

    /// "Forgot Password?" of the methods screen: the reset sheet's model for the server shown, over the same backend
    /// the sheet signs in with. `nil` when no methods screen is shown or the server offers no signed-out reset
    /// (`SignInOptions.passwordReset`, decision 15), so the link is not offered there. The reset signs nothing in:
    /// the user comes back here and signs in with the new password.
    package func makePasswordReset() -> PasswordResetModel? {
        guard let options = currentOptions, let offer = options.passwordReset.offer else {
            return nil
        }
        return PasswordResetModel(backend: backend, offer: offer)
    }

    /// Goes back from the methods to the server field.
    package func chooseAnotherServer() {
        guard case .choosing = state else {
            return
        }
        leaveMethods()
        show(.askingServer(nil))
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
            guard options.offersAnything else {
                show(.askingServer(.discovery(.noSignInMethods)))
                return
            }
            guard options.probesPasswordReset else {
                methods = options
                show(.choosing(options, nil))
                return
            }
            if let verdict = resetVerdicts[options.homeserver] {
                methods = options.applying(verdict, gaveUp: false)
                show(.choosing(options, nil))
                return
            }
            probeReset(options, retry: 0, whenOffline: .failImmediately, after: nil)
        case .prompt(let problem):
            show(.confirmingServer(problem))
        case .failed(let problem):
            show(.askingServer(.discovery(problem)))
        }
    }

    /// Shows `next`, with the methods page as the reset probe last left it when `next` shows that server's methods.
    private func show(_ next: SignInState) {
        guard let methods, let shown = next.options, shown.homeserver == methods.homeserver else {
            move(to: next)
            return
        }
        move(to: next.showing(methods))
    }

    /// Ends the methods page of the last server: its reset probe stops and its answers become stale.
    private func leaveMethods() {
        probeRound += 1
        probes.cancelAll()
        methods = nil
    }

    /// Sends the reset probe of `options`' server (DESIGN 3.22), after `delay` when one is given; retry 0 is the
    /// look-up's own probe, which the sheet waits for in `.discovering`. A probe that may fail at once offline has
    /// no answer after 5 s counts as a timeout; one that waits for the network has no such bound.
    private func probeReset(_ options: SignInOptions, retry: Int, whenOffline: OfflineBehavior, after delay: Duration?) {
        let round = probeRound
        let backend = backend
        let clock = clock
        let activity = activity
        let limit: Duration? =
            switch whenOffline {
            case .failImmediately: Self.probeLimit
            case .waitForPath: nil
            }
        let work: @MainActor @Sendable () async -> Void = { [weak self] in
            if let delay {
                do {
                    try await clock.sleep(for: delay)
                } catch {
                    return
                }
            }
            let answer = await Self.probe(
                backend, on: options.homeserver, whenOffline: whenOffline, within: limit, clock: clock, activity: activity)
            self?.probed(answer, options: options, retry: retry, round: round)
        }
        if retry == 0 {
            tasks.spawn(tracked: activity, "signIn.resetProbe", work)
        } else {
            probes.spawn(tracked: activity, "signIn.resetProbeRetry", work)
        }
    }

    /// Applies a reset probe answer to the methods page it belongs to, keeps a definitive one for the server and
    /// schedules the next retry of a temporary one: after the server's delay (5 s without one) for a 429, after 5,
    /// 15 and 45 s for the others, and as soon as the network returns offline. After three retries the link stays
    /// disabled until the server is looked up again.
    private func probed(_ answer: ResetProbeAnswer, options: SignInOptions, retry: Int, round: Int) {
        guard round == probeRound else {
            discardedResults += 1
            return
        }
        let gaveUp = retry >= Self.probeRetries
        let updated = options.applying(answer, gaveUp: gaveUp)
        methods = updated
        if case .discovering = state {
            show(.choosing(updated, nil))
        } else {
            show(state)
        }
        switch answer {
        case .offered, .notOffered:
            resetVerdicts[options.homeserver] = answer
        case .temporary(let reason):
            guard !gaveUp else {
                return
            }
            switch reason {
            case .rateLimited(let retryAfter):
                probeReset(options, retry: retry + 1, whenOffline: .failImmediately, after: retryAfter ?? Self.retryDelay(after: 0))
            case .unavailable:
                probeReset(options, retry: retry + 1, whenOffline: .failImmediately, after: Self.retryDelay(after: retry))
            case .offline:
                probeReset(options, retry: retry + 1, whenOffline: .waitForPath, after: nil)
            }
        }
    }

    /// How long a reset probe may go unanswered before it counts as a timeout.
    private static let probeLimit = Duration.seconds(5)
    /// How many times a probe with temporary answers is sent again before the link waits for the next look-up.
    private static let probeRetries = 3

    /// The delay before the retry that follows probe number `retry` (0 is the look-up's own) when it met neither a
    /// rate limit nor an offline Mac: 5, 15, then 45 s.
    nonisolated private static func retryDelay(after retry: Int) -> Duration {
        switch retry {
        case 0: .seconds(5)
        case 1: .seconds(15)
        default: .seconds(45)
        }
    }

    /// The reset probe through `backend`, counted as a temporary answer when `limit` passes on `clock` first; the
    /// probe and its limit are tracked children of `activity`.
    nonisolated private static func probe(
        _ backend: any SignInBackend, on homeserver: HomeserverURL, whenOffline: OfflineBehavior, within limit: Duration?,
        clock: OpenedClock, activity: Activity
    ) async -> ResetProbeAnswer {
        guard let limit else {
            return await backend.probePasswordReset(on: homeserver, whenOffline: whenOffline)
        }
        return await withTrackedTaskGroup(in: activity, of: ResetProbeAnswer?.self) { group in
            group.addTask("signIn.resetProbe") {
                await backend.probePasswordReset(on: homeserver, whenOffline: whenOffline)
            }
            group.addTask("signIn.resetProbe.limit") {
                do {
                    try await clock.sleep(for: limit)
                    return .temporary(.unavailable)
                } catch {
                    return nil
                }
            }
            while let answer = await group.next() {
                if let answer {
                    group.cancelAll()
                    return answer
                }
            }
            return .temporary(.unavailable)
        }
    }

    /// Starts `operation` as the current attempt of `work`.
    private func run(_ work: SignInWork, options: SignInOptions, _ operation: @escaping @Sendable () async -> SessionResult) {
        let mine = beginAttempt()
        show(.working(options, work))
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
            show(.choosing(options, notice))
        case .granted(let grant):
            if mine == attempt {
                show(.working(options, .creatingAccount))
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
            leaveMethods()
            show(.signedIn(account))
        } catch {
            guard mine == attempt else {
                discardedResults += 1
                return
            }
            show(.choosing(options, .accountNotCreated(error)))
        }
    }

    /// Shows the device grant's prompt, when its attempt is current.
    fileprivate func presentGrant(_ prompt: DeviceGrantPrompt, options: SignInOptions, attempt mine: Int) {
        guard mine == attempt else {
            return
        }
        show(.showingDeviceGrant(options, prompt))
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

/// The methods a state shows, for the reset probe's updates.
extension SignInState {
    /// The methods page this state shows or returns to, if any.
    fileprivate var options: SignInOptions? {
        switch self {
        case .choosing(let options, _), .working(let options, _), .showingDeviceGrant(let options, _), .registrationRequested(let options):
            options
        case .askingServer, .discovering, .confirmingServer, .signedIn:
            nil
        }
    }

    /// The same state over `options`.
    fileprivate func showing(_ options: SignInOptions) -> SignInState {
        switch self {
        case .choosing(_, let notice): .choosing(options, notice)
        case .working(_, let work): .working(options, work)
        case .showingDeviceGrant(_, let prompt): .showingDeviceGrant(options, prompt)
        case .registrationRequested: .registrationRequested(options)
        case .askingServer, .discovering, .confirmingServer, .signedIn: self
        }
    }
}
