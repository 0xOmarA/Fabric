package import FabricAPI
package import FabricAccount
package import FabricCore
internal import FabricJSON
internal import FabricMedia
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
    /// Measures the probes' 5 s, the delays before they are sent again and the pictures' 5 s: the continuous clock of
    /// the sheet's time source (backbone 3.7, CR-W13-41).
    private let clock: OpenedClock
    /// The tracked tasks of the sheet's time source, which the probes and picture fetches run as, so a test that moves a
    /// manual clock past a delay reads the probe's next state when `advance` returns.
    private let activity: Activity
    /// The probes' retries; separate from `tasks` so a sign-in attempt, or cancelling one, never stops them.
    private let probes = ModelTasks()
    /// The identity provider picture fetches, each bounded to 5 s; separate from `tasks` for the same reason.
    private let pictureFetches = ModelTasks()
    /// The number of the methods page whose probes and pictures may still change it; a new look-up makes older ones
    /// stale.
    private var probeRound = 0
    /// The methods page as its probes and pictures last left it, which every state showing that server's methods shows.
    private var methods: SignInOptions?
    /// The look-up's own probes that have not answered yet: step 1 keeps "Looking up…" until this is empty, so the
    /// methods page is drawn once and complete (DESIGN 3.22.5).
    private var awaitedProbes: Set<PageProbe> = []
    /// The name of the server the user typed, which the user-name hint of a refused digits-only entry completes a
    /// Matrix ID with, and which the setup window's pages name ("Looking up example.org…", "Sign in to example.org").
    package private(set) var serverName: String?
    /// The Matrix ID step 1 gave, when it gave one rather than a server address: the method page then names it in its
    /// body and has no account field (DESIGN 3.22.5).
    package private(set) var enteredUser: UserId?
    /// The definitive registration probe answer of each server, kept while the sheet is open so going back and
    /// continuing with the same server sends no second probe (DESIGN 3.22): servers rate-limit `/register`
    /// strictly (DESIGN 3.22.5).
    private var registrationVerdicts: [HomeserverURL: RegistrationProbeAnswer] = [:]
    /// The password reset requests of each server, kept while the sheet is open, so Forgot Password? pressed again
    /// continues the reset session the last reset sheet there started (`PasswordResetRequests`).
    private var resetRequests: [HomeserverURL: PasswordResetRequests] = [:]
    /// The identity provider pictures fetched, by server and icon, kept while the sheet is open so going back and
    /// continuing fetches nothing again. A fetch that gave no picture is not kept: the next look-up of the server tries
    /// it again (audit once-and-order-2, G1-2).
    private var pictureResults: [HomeserverURL: [MxcUri: DecodedImage]] = [:]
    /// What step 1's last look-up was given, which Use Anyway looks up again by the server's own address.
    private var lookedUp: DiscoveryInput?
    /// The region pop-up's selection (DESIGN 3.22.5): the country a number typed into the name field is dialled from.
    /// It starts at the Mac's region, which the composition passes; `nil` when the Mac names none, and then a number
    /// is not sent until one is chosen.
    package var phoneRegion: PhoneRegion?

    /// A sheet signing in through `backend`, creating accounts through `accounts`, timing the probes on the continuous
    /// clock of `time`, which has no default so every composition says whose time the probes' waits run on
    /// (docs/TESTING.md 2, "Clock"), and reading a typed number as dialled from `region` until the pop-up says
    /// otherwise.
    package init(backend: any SignInBackend, accounts: any AccountCompleting, deviceName: String?, time: TimeSource, region: PhoneRegion?) {
        self.backend = backend
        self.accounts = accounts
        self.deviceName = deviceName
        clock = .continuous(of: time)
        activity = time.activity
        phoneRegion = region
        super.init(.askingServer(nil))
        settles(on: tasks)
        settles(on: creations)
        settles(on: pictureFetches)
    }

    /// A sheet whose pop-up starts with no region selected, for the forms that never read a number.
    package convenience init(backend: any SignInBackend, accounts: any AccountCompleting, deviceName: String?, time: TimeSource) {
        self.init(backend: backend, accounts: accounts, deviceName: deviceName, time: time, region: nil)
    }

    /// The number of tasks still running (tests and diagnostics): zero means every started attempt, stale ones,
    /// account creations and probe retries included, has ended.
    package var runningTasks: Int {
        tasks.count + creations.count + probes.count + pictureFetches.count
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
        lookedUp = input
        serverName = Self.serverName(of: input)
        enteredUser = Self.user(of: input)
        discover(input)
    }

    /// Use Anyway of the `confirmingServer` callout (DESIGN 3.22.4, 3.22.13), the spec's `FAIL_PROMPT` answered: where
    /// `.well-known` named a homeserver and only its `m.identity_server` lacked a `base_url`, that homeserver is looked
    /// up with no identity server; otherwise the server's `.well-known` could not be used, so the server named on step 1
    /// is looked up as the homeserver itself, `https://<server name>`, without `.well-known`. Step 1's Matrix ID and
    /// server name stay, so the method page still names them. Does nothing on any other page, or when step 1 gave an
    /// address, which has no `.well-known` to skip.
    package func useServerAnyway() {
        guard case .confirmingServer(let problem) = state, let input = lookedUp else {
            return
        }
        if case .identityServerBaseURLMissing(let homeserver) = problem {
            discover(.url(homeserver))
            return
        }
        guard let server = Self.server(of: input), let homeserver = try? HomeserverURL(validating: "https://\(server.rawValue)") else {
            return
        }
        discover(.url(homeserver))
    }

    /// Change of step 1's callout (DESIGN 3.22.4): the callout goes and the field is asked for again, from the
    /// `confirmingServer` prompt or a look-up that ended with a problem. Does nothing on any other page.
    package func changeServer() {
        switch state {
        case .confirmingServer, .askingServer(.some):
            _ = beginAttempt()
            tasks.cancelAll()
            leaveMethods()
            show(.askingServer(nil))
        case .askingServer(nil), .discovering, .choosing, .working, .showingDeviceGrant, .registrationRequested, .signedIn:
            break
        }
    }

    /// Looks `input` up as a new attempt, leaving the methods page of the last server.
    private func discover(_ input: DiscoveryInput) {
        let mine = beginAttempt()
        leaveMethods()
        show(.discovering)
        let backend = backend
        tasks.spawn { [weak self] in
            let outcome = await backend.discover(input)
            self?.discovered(outcome, attempt: mine)
        }
    }

    /// Signs in with a password and what the user typed in the name field: a user name or Matrix ID, an email address,
    /// or a phone number read as dialled from `phoneRegion`, which `SignInIdentifier` tells apart. Does nothing where
    /// the options offer no password method, so a server that prefers OAuth never gets a legacy `POST /login` (spec
    /// v1.18 "OAuth 2.0 aware clients"). A number with no region chosen sends nothing and asks for one. A digits-only
    /// entry the server refuses carries the hint that a user name of digits is typed as a full Matrix ID.
    package func signIn(user: String, password: String) {
        guard let options = currentOptions, options.password else {
            return
        }
        let identifier: UserIdentifier
        switch (SignInIdentifier.reading(of: user), phoneRegion) {
        case (.number, .none):
            show(.choosing(options, .phoneRegionNeeded))
            return
        case (.number, .some(let region)), (.user, .some(let region)), (.email, .some(let region)):
            identifier = SignInIdentifier.identifier(for: user, region: region)
        case (.user, .none):
            identifier = .user(user)
        case (.email(let address), .none):
            identifier = .thirdParty(medium: "email", address: address, extensions: JSONObject())
        }
        let hint = SignInIdentifier.digitsOnlyEntry(user).flatMap { entry in serverName.map { UserNameHint(entry: entry, serverName: $0) } }
        let backend = backend
        let deviceName = deviceName
        let credentials = Passphrase(password)
        run(.password, options: options) {
            do throws(SignInFailure) {
                return .granted(.member(try await backend.signIn(user: identifier, password: credentials, on: options.homeserver, deviceName: deviceName)))
            } catch .wrongCredentials {
                return .failed(hint.map(SignInNotice.wrongCredentialsForNumber) ?? .wrongCredentials)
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

    /// Signs in through the homeserver's single sign-on. Does nothing for a choice the options do not offer. A login token
    /// the server refuses was handed back by the browser moments ago, so it expired on the server's pages or was used
    /// already: that is said as such, never as a wrong password (audit test-strength-3, B18).
    package func signIn(singleSignOn choice: SingleSignOnChoice) {
        guard let options = currentOptions, options.singleSignOn.contains(choice) else {
            return
        }
        let backend = backend
        let deviceName = deviceName
        let observer = FinishPresentation(model: self, attempt: attempt + 1, options: options)
        run(.singleSignOn, options: options) {
            do throws(SignInFailure) {
                return .granted(
                    .member(
                        try await backend.signInWithSSO(
                            on: options.homeserver, provider: choice.provider, intent: .signIn, deviceName: deviceName, observer: observer)))
            } catch .wrongCredentials {
                return .failed(.browserSignInExpired)
            } catch {
                return .failed(SignInNotice(error))
            }
        }
    }

    /// Create Account… by DESIGN 3.22.5's route 2: the browser sheet on `/login/sso/redirect` with `action=register`,
    /// the server's own page, so `POST /register` is never sent. Does nothing unless route 2 is the options' way to
    /// create an account.
    package func createAccountInBrowser() {
        guard let options = currentOptions, options.accountCreation == .singleSignOn else {
            return
        }
        let backend = backend
        let deviceName = deviceName
        let observer = FinishPresentation(model: self, attempt: attempt + 1, options: options)
        run(.singleSignOn, options: options) {
            do throws(SignInFailure) {
                return .granted(
                    .member(
                        try await backend.signInWithSSO(
                            on: options.homeserver, provider: .homeserverChoice, intent: .signUp, deviceName: deviceName, observer: observer)))
            } catch .wrongCredentials {
                return .failed(.browserSignInExpired)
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
        let observer = FinishPresentation(model: self, attempt: attempt + 1, options: options)
        run(.oauth(intent), options: options) {
            do throws(OAuthFailure) {
                return .granted(
                    .member(try await backend.signInWithOAuth(metadata: offer.metadata, on: options.homeserver, intent: intent, observer: observer)))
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

    /// Hands over to the legacy registration form, only where it is the options' way to create an account and the
    /// registration probe found registration open: never on a server whose `m.login.sso` prefers OAuth, where
    /// `POST /register` must not be used (spec v1.18, EI S14), and never while the probe waits or after it gave up.
    package func requestRegistration() {
        guard case .choosing(let options, _) = state, options.accountCreation == .legacyRegistration, options.registration.offer != nil else {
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
        let requests = resetRequests[options.homeserver] ?? PasswordResetRequests()
        resetRequests[options.homeserver] = requests
        return PasswordResetModel(backend: backend, offer: offer, requests: requests)
    }

    /// Drops the methods page's notice of the last attempt: the user pressed Continue again over a field left empty,
    /// which the page answers instead, so the old attempt's notice does not come back once the field is typed into.
    /// Does nothing while anything else shows.
    package func dismissNotice() {
        guard case .choosing(let options, .some) = state else {
            return
        }
        show(.choosing(options, nil))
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
            openMethods(options)
        case .prompt(let problem):
            show(.confirmingServer(problem))
        case .failed(let problem):
            show(.askingServer(.discovery(problem)))
        }
    }

    /// Shows `next`, with the methods page as its probe and pictures last left it when `next` shows that server's methods.
    private func show(_ next: SignInState) {
        guard let methods, let shown = next.options, shown.homeserver == methods.homeserver else {
            move(to: next)
            return
        }
        move(to: next.showing(methods))
    }

    /// Ends the methods page of the last server: its probes and picture fetches stop and their answers become stale.
    private func leaveMethods() {
        probeRound += 1
        probes.cancelAll()
        pictureFetches.cancelAll()
        methods = nil
        awaitedProbes = []
    }

    /// Shows the methods page of `options` once its probes have answered (DESIGN 3.22.5's probe rule): a probe whose
    /// link the page can draw is sent after discovery, so after `GET /login` and `GET /auth_metadata` answered, unless
    /// the server's definitive answer is kept from an earlier look-up, and step 1 keeps "Looking up…" until it has
    /// answered. The identity provider pictures are fetched beside them and fill in the
    /// page as they arrive.
    private func openMethods(_ options: SignInOptions) {
        var page = options
        var sending: [PageProbe] = []
        if page.probesRegistration {
            if let verdict = registrationVerdicts[page.homeserver] {
                page = page.applying(registration: verdict, gaveUp: false)
            } else {
                sending.append(.registration)
            }
        }
        for (icon, result) in pictureResults[page.homeserver] ?? [:] {
            page = page.applying(picture: result, of: icon)
        }
        methods = page
        awaitedProbes = Set(sending)
        if sending.isEmpty {
            show(.choosing(page, nil))
        }
        for probe in sending {
            send(probe, on: page.homeserver, retry: 0, whenOffline: .failImmediately, after: nil)
        }
        for icon in page.picturesToFetch {
            fetchPicture(icon, on: page.homeserver)
        }
    }

    /// Sends `probe` to `homeserver` (DESIGN 3.22's probe rule), after `delay` when one is given; retry 0 is the
    /// look-up's own probe, which the sheet waits for in `.discovering`. A probe that may fail at once offline has no
    /// answer after 5 s counts as a timeout; one that waits for the network has no such bound.
    private func send(_ probe: PageProbe, on homeserver: HomeserverURL, retry: Int, whenOffline: OfflineBehavior, after delay: Duration?) {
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
            let answer = await Self.bounded(within: limit, clock: clock, activity: activity, timeout: probe.timeout) {
                await probe.ask(backend, on: homeserver, whenOffline: whenOffline)
            }
            self?.probed(answer, on: homeserver, retry: retry, round: round)
        }
        if retry == 0 {
            tasks.spawn(tracked: activity, probe.label, work)
        } else {
            probes.spawn(tracked: activity, probe.retryLabel, work)
        }
    }

    /// Applies a probe answer to the methods page it belongs to, keeps a definitive one for the server and schedules
    /// the next retry of a temporary one: after the server's delay (5 s without one) for a 429, after 5, 15 and 45 s
    /// for the others, and as soon as the network returns offline. After three retries the link stays disabled until
    /// the server is looked up again. Step 1 gives way to the methods page once the look-up's last probe answered.
    private func probed(_ answer: PageProbeAnswer, on homeserver: HomeserverURL, retry: Int, round: Int) {
        guard round == probeRound, let current = methods, current.homeserver == homeserver else {
            discardedResults += 1
            return
        }
        let gaveUp = retry >= Self.probeRetries
        let updated: SignInOptions
        let delay: ProbeDelay?
        switch answer {
        case .registration(let registration):
            updated = current.applying(registration: registration, gaveUp: gaveUp)
            switch registration {
            case .offered, .notOffered:
                registrationVerdicts[homeserver] = registration
                delay = nil
            case .temporary(let reason):
                delay = reason
            }
        }
        methods = updated
        awaitedProbes.remove(answer.probe)
        if case .discovering = state {
            if awaitedProbes.isEmpty {
                show(.choosing(updated, nil))
            }
        } else {
            show(state)
        }
        guard let delay, !gaveUp else {
            return
        }
        switch delay {
        case .rateLimited(let retryAfter):
            send(answer.probe, on: homeserver, retry: retry + 1, whenOffline: .failImmediately, after: retryAfter ?? Self.retryDelay(after: 0))
        case .unavailable:
            send(answer.probe, on: homeserver, retry: retry + 1, whenOffline: .failImmediately, after: Self.retryDelay(after: retry))
        case .offline:
            send(answer.probe, on: homeserver, retry: retry + 1, whenOffline: .waitForPath, after: nil)
        }
    }

    /// Fetches the picture of the identity providers whose icon is `icon` (owner decision 16, answer 1), bounded to
    /// 5 s; a failure, a timeout or bytes that are no image leave the name alone. A picture is kept for the server
    /// while the sheet is open; a fetch that gave none is tried again at the server's next look-up.
    private func fetchPicture(_ icon: MxcUri, on homeserver: HomeserverURL) {
        let round = probeRound
        let backend = backend
        let clock = clock
        let activity = activity
        pictureFetches.spawn(tracked: activity, "signIn.providerPicture") { [weak self] in
            let fetched = await Self.bounded(within: Self.probeLimit, clock: clock, activity: activity, timeout: .unavailable) {
                await backend.identityProviderIcon(icon, on: homeserver)
            }
            let picture = await Self.decode(fetched)
            self?.pictured(picture, of: icon, on: homeserver, round: round)
        }
    }

    /// Applies a fetched picture to the methods page it belongs to and keeps it for the server.
    private func pictured(_ picture: DecodedImage?, of icon: MxcUri, on homeserver: HomeserverURL, round: Int) {
        guard round == probeRound, let current = methods, current.homeserver == homeserver else {
            discardedResults += 1
            return
        }
        if let picture {
            pictureResults[homeserver, default: [:]][icon] = picture
        }
        methods = current.applying(picture: picture, of: icon)
        show(state)
    }

    /// The image of a fetched picture at the button's size (16 pt, 32 pixels on a Retina display), `nil` when nothing
    /// was fetched or the bytes are no image.
    @concurrent
    nonisolated private static func decode(_ fetched: IdentityProviderIconFetch) async -> DecodedImage? {
        guard case .fetched(let bytes) = fetched, let target = try? TargetPixels(Self.pictureSide) else {
            return nil
        }
        do throws(MediaFailure) {
            switch try await ImageDecoder.decode(.data(Data(bytes)), target: target) {
            case .still(let image): return image
            case .animated(let frames): return frames.first
            }
        } catch {
            return nil
        }
    }

    /// The side, in pixels, a picture is decoded at.
    nonisolated private static let pictureSide = 32
    /// How long a probe or a picture fetch may go unanswered before it counts as a timeout.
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

    /// `operation`'s answer, or `timeout` when `limit` passes on `clock` first; both are tracked children of
    /// `activity`. Without a limit the operation is awaited however long it takes.
    nonisolated private static func bounded<Answer: Sendable>(
        within limit: Duration?, clock: OpenedClock, activity: Activity, timeout: Answer, _ operation: @escaping @Sendable () async -> Answer
    ) async -> Answer {
        guard let limit else {
            return await operation()
        }
        return await withTrackedTaskGroup(in: activity, of: Answer?.self) { group in
            group.addTask("signIn.bounded") {
                await operation()
            }
            group.addTask("signIn.bounded.limit") {
                do {
                    try await clock.sleep(for: limit)
                    return timeout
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
            return timeout
        }
    }

    /// The server name of a typed Matrix ID or server name; none for an address.
    private static func server(of input: DiscoveryInput) -> ServerName? {
        switch input {
        case .userId(let user): user.server
        case .serverName(let name): name
        case .url: nil
        }
    }

    /// The Matrix ID of a typed Matrix ID; none for a server name or address.
    private static func user(of input: DiscoveryInput) -> UserId? {
        if case .userId(let user) = input {
            return user
        }
        return nil
    }

    /// The server name the user-name hint completes a Matrix ID with: the name typed, the server of a typed Matrix
    /// ID, or the host (and port) of a typed address.
    private static func serverName(of input: DiscoveryInput) -> String? {
        switch input {
        case .serverName(let name): name.rawValue
        case .userId(let user): user.server.rawValue
        case .url(let homeserver):
            homeserver.url.host(percentEncoded: false).map { host in homeserver.url.port.map { "\(host):\($0)" } ?? host }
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

    /// Shows how the finishing of a browser sign-in goes, when its attempt is current and still running.
    fileprivate func presentFinish(_ step: SignInFinishStep, options: SignInOptions, attempt mine: Int) {
        guard mine == attempt, case .working(_, let work) = state, work != .creatingAccount else {
            return
        }
        show(.working(options, .finishing(step)))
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

/// Passes how the finishing of a browser sign-in goes to the model, which shows it as the page's status line.
@MainActor
private final class FinishPresentation: SignInFinishObserver {
    /// The model; weak so a closed sheet frees it.
    private weak let model: SignInModel?
    /// The attempt that asked.
    private let attempt: Int
    /// The methods screen the sign-in started from.
    private let options: SignInOptions

    /// An observer for the model's attempt.
    init(model: SignInModel, attempt: Int, options: SignInOptions) {
        self.model = model
        self.attempt = attempt
        self.options = options
    }

    /// Shows `step` on the main actor.
    nonisolated func finishing(_ step: SignInFinishStep) async {
        await present(step)
    }

    /// Hands the step to the model.
    @MainActor
    private func present(_ step: SignInFinishStep) {
        model?.presentFinish(step, options: options, attempt: attempt)
    }
}

/// The methods a state shows, for the probe's and pictures' updates.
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

/// The methods page's probe (DESIGN 3.22.5's probe rule): the registration probe of Create Account…. Forgot Password?
/// has none: the spec's only signed-out answer to whether a server resets passwords is the 401 of a password change,
/// and the sign-in page never sends one to find out.
nonisolated private enum PageProbe: Sendable, Hashable {
    /// `POST /register` with `{}` (`SignInBackend.probeRegistration`).
    case registration

    /// Sends the probe through `backend`.
    func ask(_ backend: any SignInBackend, on homeserver: HomeserverURL, whenOffline: OfflineBehavior) async -> PageProbeAnswer {
        switch self {
        case .registration: .registration(await backend.probeRegistration(on: homeserver, whenOffline: whenOffline))
        }
    }

    /// What a probe with no answer within 5 s counts as: a temporary answer.
    var timeout: PageProbeAnswer {
        switch self {
        case .registration: .registration(.temporary(.unavailable))
        }
    }

    /// The tracked task label of the look-up's own probe.
    var label: String {
        switch self {
        case .registration: "signIn.registrationProbe"
        }
    }

    /// The tracked task label of a retry.
    var retryLabel: String {
        switch self {
        case .registration: "signIn.registrationProbeRetry"
        }
    }
}

/// The answer of the methods page's probe.
nonisolated private enum PageProbeAnswer: Sendable {
    /// The registration probe's.
    case registration(RegistrationProbeAnswer)

    /// The probe that answered.
    var probe: PageProbe {
        switch self {
        case .registration: .registration
        }
    }
}
