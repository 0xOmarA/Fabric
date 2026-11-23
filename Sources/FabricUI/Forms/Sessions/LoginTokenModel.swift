package import FabricAPI
package import FabricAccount
package import FabricCore
package import FabricPresentation

/// A login token generated for signing in another device (`POST /login/get_token`): single-use and secret, so it is
/// held only by the model that shows it and is never logged or stored. Unloggable like the other secrets of backbone 7.3:
/// no printable conformance and an empty mirror; the sheet reads the text through `revealForDisplay()`.
nonisolated package struct LoginTokenText: Sendable, Equatable, CustomReflectable {
    /// The token text.
    private let text: String

    /// Wraps a token the server issued.
    package init(_ text: String) {
        self.text = text
    }

    /// The text the sheet shows and copies for the user to type on the other device.
    package func revealForDisplay() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Whether the account may generate a login token now, the gating fact of "Sign in another device" (owner decision 15).
nonisolated package enum LoginTokenAvailability: Sendable, Equatable {
    /// The server's `m.get_login_token` capability is enabled.
    case available
    /// It is not, for this reason; the action is not offered.
    case unavailable(LoginTokenUnavailability)

    /// The availability for an account whose tokens `api` issued with `access`, on a server whose `/capabilities`
    /// answer is `capabilities` (`capabilities.yaml`, `m.get_login_token`). A guest never generates one: its list of
    /// operations (`guest_access.md`) has no `POST /login/get_token` (EI S12). An account signed in through OAuth 2.0
    /// never does either: the endpoint authenticates by UIA, which "is not compatible with the OAuth 2.0 API", and a
    /// client "MUST only use the API that was used to obtain their current access token" (client-server `_index.md`).
    /// Otherwise only an explicit `enabled: true` makes it available, because "when not listed, clients SHOULD assume
    /// the user is unable to generate tokens"; facts not read yet offer nothing until they are.
    package init(api: AuthAPI, access: TokenAccess, capabilities: Knowledge<ServerCapabilities>) {
        switch access {
        case .guest:
            self = .unavailable(.guestAccount)
            return
        case .member:
            break
        }
        switch api {
        case .oauth:
            self = .unavailable(.signedInThroughOAuth)
            return
        case .legacy:
            break
        }
        switch capabilities {
        case .known(let known):
            switch known.getLoginToken?.enabled {
            case .some(true): self = .available
            case .some(false): self = .unavailable(.disabled)
            case .none: self = .unavailable(.notAdvertised)
            }
        case .confirmedAbsent: self = .unavailable(.notAdvertised)
        case .unknown, .unavailable: self = .unavailable(.notYetKnown)
        }
    }
}

/// Why the account may not generate a login token.
nonisolated package enum LoginTokenUnavailability: Sendable, Equatable {
    /// The server's capabilities do not list `m.get_login_token` (or the server has no `/capabilities`).
    case notAdvertised
    /// The server lists `m.get_login_token` with `enabled: false`.
    case disabled
    /// The account's server facts or stored credentials were not read yet, or cannot be read now.
    case notYetKnown
    /// The account's tokens were issued through the OAuth 2.0 API, whose sessions cannot answer the endpoint's UIA.
    case signedInThroughOAuth
    /// The account is a guest, whose operations (`guest_access.md`) do not include the endpoint.
    case guestAccount
}

/// How a request for a login token ended.
nonisolated package enum LoginTokenIssue: Sendable, Equatable {
    /// The server issued `token`, valid for `lifetime` from its answer (`expires_in_ms`).
    case issued(LoginTokenText, lifetime: Duration)
    /// The account may not generate tokens; nothing was sent.
    case unavailable(LoginTokenUnavailability)
    /// The user cancelled the authentication.
    case cancelled
    /// The server asked to wait this long before the next request (`M_LIMIT_EXCEEDED`; `login_token.yaml` asks servers
    /// to allow about one request per minute).
    case rateLimited(retryAfter: Duration)
    /// It failed.
    case failed(LoginTokenFailure)

    /// The wait after a rate-limit answer that states none: the one request per minute `login_token.yaml` suggests.
    package static let unstatedRetryWait = Duration.seconds(60)
}

/// Why generating a login token failed.
nonisolated package enum LoginTokenFailure: Sendable, Equatable {
    /// The interactive authentication could not be completed (no flow Fabric can answer, a stage that makes no
    /// progress, the fallback page could not be shown).
    case authenticationAbandoned(UIAAbandonment)
    /// The server refused the request with this answer.
    case refused(MatrixErrorKind)
    /// The request did not get an answer Fabric can use.
    case connection(ConnectionNotice)
}

/// Generates login tokens for one account: the app role reads the gating fact from the account's stored server facts and
/// sends `POST /login/get_token`, answering its interactive authentication through `responder`.
nonisolated package protocol LoginTokenIssuing: Sendable {
    /// Whether the account may generate a token, as its stored facts say now.
    func availability() async -> LoginTokenAvailability
    /// Reports the availability now and again whenever the stored facts change, until the calling task is cancelled.
    func followAvailability(_ report: @escaping @MainActor @Sendable (LoginTokenAvailability) -> Void) async
    /// Asks the server for a token, answering the authentication it asks for through `responder`.
    func issue(responder: any UIAResponder) async -> LoginTokenIssue
}

/// What the "Sign in another device" sheet is doing.
nonisolated package enum LoginTokenActivity: Sendable, Equatable {
    /// Nothing runs and no token is shown.
    case idle
    /// The request runs; the server may be asking for the user's password through the authentication sheet.
    case authenticating
    /// The token is shown with the time left before the server stops accepting it.
    case showing(LoginTokenText, remaining: Duration)
    /// The token's lifetime ended; it was cleared.
    case expired
    /// The server refused another request for now; a new one may be asked for once `remaining` has passed, and
    /// `generate()` does nothing until then.
    case rateLimited(remaining: Duration)
    /// Generating failed.
    case failed(LoginTokenFailure)
}

/// What the "Sign in another device" sheet shows.
nonisolated package struct LoginTokenState: Sendable, Equatable {
    /// Whether the action is offered, and why not.
    package let availability: LoginTokenAvailability
    /// What runs or is shown.
    package let activity: LoginTokenActivity

    /// A state of its parts, for the model and for tests that state what they expect.
    package init(availability: LoginTokenAvailability, activity: LoginTokenActivity) {
        self.availability = availability
        self.activity = activity
    }
}

/// The model of Settings › Accounts' "Sign in another device" (`login_token.yaml`, EI 1.9): a login token generated
/// behind the server's interactive authentication, shown with a countdown until it expires.
///
/// It is offered only to an account whose tokens the legacy API issued, while its server facts list
/// `m.get_login_token` with `enabled: true` (`LoginTokenAvailability`, owner decision 15). Generating asks through the authentication sheet the account's panes
/// share, because the server must always ask the user again. The token is held only in `state` while it is shown: the
/// countdown runs on the continuous clock of the injected time source, as a tracked task of its activity (backbone 3.7),
/// and clears it when the lifetime the server stated has passed (counted from when
/// the answer reached the model, so it can only end later than the server's by the time the answer travelled), and
/// `dismiss()` clears it at once. Nothing writes it to a log or a store. A rate-limit answer is a temporary state: the
/// wait it states (60 seconds when it states none) counts down on the same clock, `generate()` does nothing while it
/// runs, and it ends in `idle`, from which the next request asks for authentication again.
///
/// ```swift
/// model.start()
/// if model.offered { model.generate() }
/// ```
package final class LoginTokenModel: StateModel<LoginTokenState> {
    /// Requests the tokens.
    private let issuer: any LoginTokenIssuing
    /// The sheet that answers the request's authentication.
    package let stages: UIAStageModel
    /// Measures the countdown.
    private let clock: OpenedClock
    /// The tracked tasks of the time source, which the countdowns run as.
    private let activity: Activity
    /// Follows the availability.
    private let follower: ModelTasks
    /// The running request.
    private let request: ModelTasks
    /// The running countdown.
    private let countdown: ModelTasks
    /// The number of the request that may still change the state; older requests are stale.
    private var attempt = 0

    /// A model over `issuer`, with `stages` for the authentication and the countdown on the continuous clock of `time`,
    /// which has no default so every composition says whose time the countdown runs on (docs/TESTING.md 2, "Clock"); its
    /// tasks count in `census` (the account's composition's when the composition builds it, so the follower and the
    /// request count in its activity however the pane was first asked for).
    package init(issuer: any LoginTokenIssuing, stages: UIAStageModel, time: TimeSource, census: ResourceCensus = .standalone()) {
        self.issuer = issuer
        self.stages = stages
        clock = .continuous(of: time)
        activity = time.activity
        follower = ModelTasks(census: census)
        request = ModelTasks(census: census)
        countdown = ModelTasks(census: census)
        super.init(LoginTokenState(availability: .unavailable(.notYetKnown), activity: .idle))
        settles(on: request)
    }

    /// Whether "Sign in another device" is offered.
    package var offered: Bool {
        state.availability == .available
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        follower.count + request.count + countdown.count
    }

    /// Starts following the availability, once.
    package func start() {
        guard follower.count == 0 else {
            return
        }
        let issuer = issuer
        follower.spawn { [weak self] in
            await issuer.followAvailability { availability in
                self?.update(availability)
            }
        }
    }

    /// Generates a token when the action is offered, no request runs and the server is not making the account wait.
    package func generate() {
        guard offered, Self.allowsRequest(during: state.activity) else {
            return
        }
        countdown.cancelAll()
        attempt += 1
        let mine = attempt
        move(to: LoginTokenState(availability: state.availability, activity: .authenticating))
        let issuer = issuer
        let stages = stages
        request.spawn { [weak self] in
            let issue = await issuer.issue(responder: stages.responder(for: .signInCode))
            guard let self, attempt == mine else { return }
            stages.ended(.signInCode)
            ended(issue, attempt: mine)
        }
    }

    /// Clears what is shown: the token, its expiry or a failure; a running request is stopped, and the authentication
    /// sheet it may be waiting on is closed. A rate-limit wait stays: it is the server's, and closing the sheet does not
    /// end it.
    package func dismiss() {
        if case .rateLimited = state.activity {
            return
        }
        let waiting = state.activity == .authenticating
        attempt += 1
        request.cancelAll()
        countdown.cancelAll()
        if waiting {
            stages.cancel()
        }
        move(to: LoginTokenState(availability: state.availability, activity: .idle))
    }

    /// Applies a new availability; what runs or is shown stays, since a shown token stays valid on the server.
    private func update(_ availability: LoginTokenAvailability) {
        move(to: LoginTokenState(availability: availability, activity: state.activity))
    }

    /// Applies the end of request `mine` when it is current.
    private func ended(_ issue: LoginTokenIssue, attempt mine: Int) {
        guard mine == attempt else {
            return
        }
        switch issue {
        case .issued(let token, let lifetime):
            guard lifetime > .zero else {
                move(to: LoginTokenState(availability: state.availability, activity: .expired))
                return
            }
            move(to: LoginTokenState(availability: state.availability, activity: .showing(token, remaining: lifetime)))
            count(down: token, lifetime: lifetime, attempt: mine)
        case .unavailable(let reason):
            move(to: LoginTokenState(availability: .unavailable(reason), activity: .idle))
        case .cancelled:
            move(to: LoginTokenState(availability: state.availability, activity: .idle))
        case .rateLimited(let delay):
            guard delay > .zero else {
                move(to: LoginTokenState(availability: state.availability, activity: .idle))
                return
            }
            move(to: LoginTokenState(availability: state.availability, activity: .rateLimited(remaining: delay)))
            wait(out: delay, attempt: mine)
        case .failed(let failure):
            move(to: LoginTokenState(availability: state.availability, activity: .failed(failure)))
        }
    }

    /// Counts the lifetime of `token` down second by second and clears it when it has passed.
    private func count(down token: LoginTokenText, lifetime: Duration, attempt mine: Int) {
        let clock = clock
        countdown.spawn(tracked: activity, "loginToken.expiry") { [weak self] in
            let ended = await Self.countDown(lifetime, on: clock) { remaining in
                self?.tick(token, remaining: remaining, attempt: mine)
            }
            guard ended else {
                return
            }
            self?.expire(attempt: mine)
        }
    }

    /// Counts the server's wait down second by second and returns to idle when it has passed.
    private func wait(out delay: Duration, attempt mine: Int) {
        let clock = clock
        countdown.spawn(tracked: activity, "loginToken.rateLimit") { [weak self] in
            let ended = await Self.countDown(delay, on: clock) { remaining in
                self?.waiting(remaining: remaining, attempt: mine)
            }
            guard ended else {
                return
            }
            self?.waited(attempt: mine)
        }
    }

    /// Shows the wait's `remaining` time while request `mine` is the current one.
    private func waiting(remaining: Duration, attempt mine: Int) {
        guard mine == attempt else {
            return
        }
        move(to: LoginTokenState(availability: state.availability, activity: .rateLimited(remaining: remaining)))
    }

    /// Ends the wait of request `mine` when it is still shown, so a new code may be asked for.
    private func waited(attempt mine: Int) {
        guard mine == attempt, case .rateLimited = state.activity else {
            return
        }
        move(to: LoginTokenState(availability: state.availability, activity: .idle))
    }

    /// Whether a new request may start while `activity` is shown: not while one runs, nor while the server makes the
    /// account wait.
    private static func allowsRequest(during activity: LoginTokenActivity) -> Bool {
        switch activity {
        case .authenticating, .rateLimited: false
        case .idle, .showing, .expired, .failed: true
        }
    }

    /// Shows `remaining` while request `mine` is the current one.
    private func tick(_ token: LoginTokenText, remaining: Duration, attempt mine: Int) {
        guard mine == attempt else {
            return
        }
        move(to: LoginTokenState(availability: state.availability, activity: .showing(token, remaining: remaining)))
    }

    /// Clears the token of request `mine` when it is still shown.
    private func expire(attempt mine: Int) {
        guard mine == attempt, case .showing = state.activity else {
            return
        }
        move(to: LoginTokenState(availability: state.availability, activity: .expired))
    }

    /// Sleeps on `clock` until each whole second of `lifetime` has passed, reporting the time left after each, and the
    /// rest of it at the end; the deadlines are fixed from the start, so a late wakeup never stretches the lifetime.
    /// Returns whether the lifetime passed (false when the task was cancelled first).
    private static func countDown(_ lifetime: Duration, on clock: OpenedClock, report: @MainActor (Duration) -> Void) async -> Bool {
        let start = clock.now
        var elapsed = Duration.zero
        while elapsed < lifetime {
            let next = min(elapsed + .seconds(1), lifetime)
            do {
                try await clock.sleep(until: start.advanced(by: next))
            } catch {
                return false
            }
            elapsed = next
            if elapsed < lifetime {
                report(lifetime - elapsed)
            }
        }
        return true
    }
}
