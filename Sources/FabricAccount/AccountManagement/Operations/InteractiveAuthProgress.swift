package import FabricAPI
package import FabricJSON
package import Foundation

/// The user-interactive authentication of one parked operation (`UIAProgress`, ES 1.2.3; EI 1.9), persisted in
/// the intent's payload so a kill during UIA resumes at the same session.
///
/// The progress holds the server's last challenge rather than the engine's state: `UIAExchange` is a pure
/// function of it, so the owner (when the server answers) and the UI (when it renders the sheet) recompute the
/// same next step from the stored challenge. A server that expired the session answers the next attempt with a
/// fresh challenge, which simply replaces the stored one (A10).
///
/// | State | Next attempt | Intent |
/// |-------|--------------|--------|
/// | `notStarted` | no `auth` | runs |
/// | `awaitingUser(challenge)` | none until the user answers | parked `interactiveAuthRequired` |
/// | `submitting(auth)` | this `auth` | runs |
///
/// ```swift
/// switch progress.receiving(challenge, in: context.interactiveAuth) {
/// case .submit(let next): payload = payload.with(next)      // m.login.dummy, sent at once
/// case .askUser(let next): payload = payload.with(next)     // parks for the sheet
/// }
/// ```
package enum InteractiveAuthProgress: Sendable, Equatable, JSONCodable {
    /// No challenge yet.
    case notStarted
    /// The server's challenge waits for the user's answer.
    case awaitingUser(UIAChallenge)
    /// The next attempt carries this stage answer.
    case submitting(InteractiveAuthAttempt)

    /// The `auth` object of the next attempt.
    package var submission: InteractiveAuthSubmission {
        switch self {
        case .notStarted, .awaitingUser: .none
        case .submitting(let attempt): .auth(attempt.auth)
        }
    }

    /// What follows a challenge the server answered the latest attempt with: automatic stages (`m.login.dummy`, terms
    /// without policies) are submitted at once; anything else, including a flow the sheet cannot finish, stage
    /// parameters the exchange stops on and an automatic stage the server asks for again without completing anything
    /// since, waits for the user. The sheet's prompt (`InteractiveAuthPrompt`) ends the last three typed
    /// (`UIAImpasse`) instead of asking, and nothing is submitted for them. Planning uses
    /// `SupportedAuthStages.parkedOperation`, the stages the sheet can finish.
    package func receiving(_ challenge: UIAChallenge, in context: UIAContext) -> InteractiveAuthStep {
        if case .submitting(let previous) = self, previous.completedBefore == challenge.completed {
            switch previous.auth.stage {
            case .dummy, .terms:
                return .askUser(.awaitingUser(challenge))
            case .password, .registrationToken, .recaptcha, .emailIdentity, .msisdn, .oauth, .sso, .sessionOnly, .other:
                break
            }
        }
        var exchange = UIAExchange(context: context.with(phone: .fallbackPage), supported: .parkedOperation)
        switch exchange.receive(challenge) {
        case .submit(let auth):
            return .submit(.submitting(InteractiveAuthAttempt(auth: auth, completedBefore: challenge.completed)))
        case .ask, .openBrowser, .requestEmailToken, .requestPhoneToken, .submitPhoneCode, .stop:
            return .askUser(.awaitingUser(challenge))
        }
    }

    /// Decodes the JSON form `{"state": "notStarted" | "awaitingUser" | "submitting", ...}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "state") {
        case "notStarted":
            self = .notStarted
        case "awaitingUser":
            self = .awaitingUser(try json.decode(UIAChallenge.self, at: "challenge"))
        case "submitting":
            self = .submitting(
                InteractiveAuthAttempt(
                    auth: try json.decode(UIAAuthData.self, at: "auth"),
                    completedBefore: try json.decode([AuthStageType].self, at: "completedBefore")))
        default:
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "account.interactiveAuth.state")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .notStarted:
            ["state": "notStarted"]
        case .awaitingUser(let challenge):
            ["state": "awaitingUser", "challenge": challenge.jsonValue()]
        case .submitting(let attempt):
            ["state": "submitting", "auth": attempt.auth.jsonValue(), "completedBefore": attempt.completedBefore.jsonValue()]
        }
    }
}

/// One stage answer on its way.
package struct InteractiveAuthAttempt: Sendable, Equatable {
    /// The `auth` object.
    package let auth: UIAAuthData
    /// The stages the server had completed when it was chosen: a dummy stage answered by a challenge with the
    /// same completed stages made no progress.
    package let completedBefore: [AuthStageType]

    /// An attempt of `auth` chosen when the server had completed `completedBefore`.
    package init(auth: UIAAuthData, completedBefore: [AuthStageType]) {
        self.auth = auth
        self.completedBefore = completedBefore
    }
}

/// What a challenge leads to.
package enum InteractiveAuthStep: Sendable, Equatable {
    /// Submit at once with this progress.
    case submit(InteractiveAuthProgress)
    /// Park for the user with this progress.
    case askUser(InteractiveAuthProgress)
}

/// The sheet's side of a parked operation (ES 1.4.5): what to ask and how the user's answer becomes the reply
/// the `account.provideInteractiveAuth` command carries to the owner.
///
/// It plans with `SupportedAuthStages.parkedOperation` and completes a phone stage in its fallback page, since a
/// parked operation has no token request of its own. A challenge it can never finish (`impasse`) is never asked: any
/// answer but cancel ends it typed. A browser step (`m.oauth`, SSO, a fallback page) is answered in two steps:
/// Continue in Browser opens the page (`openPage`), and Done replies with the session alone, whose answer from the
/// server is the only completion signal (ES 1.2.3, DESIGN 3.22.12).
///
/// ```swift
/// let prompt = InteractiveAuthPrompt(challenge: challenge, context: context.interactiveAuth)
/// show(prompt.request)
/// let reply = prompt.reply(to: .password(Passphrase(typed)))
/// try await submitter.submit(Command(InteractiveAuthCommand(intent: id, kind: kind, reply: reply), ...))
/// ```
package struct InteractiveAuthPrompt: Sendable {
    /// The challenge the intent parked with.
    private let challenge: UIAChallenge
    /// The account's UIA context, its phone stage in the fallback page.
    private let context: UIAContext

    /// The prompt of `challenge`.
    package init(challenge: UIAChallenge, context: UIAContext) {
        self.challenge = challenge
        self.context = context.with(phone: .fallbackPage)
    }

    /// What the sheet shows: the planner's next step for the challenge.
    package var request: UIAStageRequest {
        UIAStageRequest(
            session: challenge.session, step: UIAPlanner.next(for: challenge, supported: .parkedOperation, context: context),
            previousAttempt: challenge.stageError)
    }

    /// Why the challenge can never be finished from the sheet, or `nil` when the sheet can answer it. The prompt sees
    /// an automatic stage only when the server asked for it again without progress: an account operation's
    /// `receiving` and an identity operation's `IdentityAuthentication.receiving` (FabricE2EE) submit it otherwise.
    /// It sees a token stage only if the context could request one, which the prompt's never can.
    package var impasse: UIAImpasse? {
        switch request.step {
        case .unsupported(let flows):
            .unsupported(flows)
        case .invalidParameters(let problem):
            .invalidParameters(problem)
        case .submitDummy:
            .noProgress(.dummy)
        case .submitTerms:
            .noProgress(.terms)
        case .collectEmailAddress, .awaitEmailValidation, .collectPhoneNumber, .awaitPhoneValidation:
            .unsupported(challenge.flows)
        case .collectPassword, .acceptTerms, .collectRegistrationToken, .completeInBrowser:
            nil
        }
    }

    /// The reply for the user's `answer` to the request: the stage answer to submit, a browser page to open, the
    /// typed end of a challenge the sheet can never finish, or a cancellation. An answer that does not fit a request
    /// the sheet can finish asks again.
    package func reply(to answer: UIAAnswer) -> InteractiveAuthPromptOutcome {
        if case .cancel = answer {
            return .reply(.cancel)
        }
        if let impasse {
            return .end(impasse)
        }
        var exchange = UIAExchange(context: context, supported: .parkedOperation)
        switch exchange.receive(challenge) {
        case .ask, .openBrowser:
            return outcome(of: exchange.answer(answer))
        case .submit, .requestEmailToken, .requestPhoneToken, .submitPhoneCode, .stop:
            return .end(.unsupported(challenge.flows))
        }
    }

    /// The reply once the user finished the page of a browser stage (`m.oauth`, a fallback page): the session
    /// alone, whose answer from the server is the only completion signal (ES 1.2.3). It is the reply to Done.
    package func browserClosed() -> InteractiveAuthPromptOutcome {
        reply(to: .browserFinished)
    }

    /// The outcome of the exchange's action after an answer. A token request the sheet cannot make is never planned
    /// (`parkedOperation`, the phone stage in its page); should one come, it ends typed rather than asking again.
    private func outcome(of action: UIAAction) -> InteractiveAuthPromptOutcome {
        switch action {
        case .submit(let auth):
            .reply(.submit(InteractiveAuthAttempt(auth: auth, completedBefore: challenge.completed)))
        case .ask(let again):
            .askAgain(again)
        case .openBrowser(let url, _):
            .openPage(url, request.with(browser: .opened))
        case .stop:
            .reply(.cancel)
        case .requestEmailToken, .requestPhoneToken, .submitPhoneCode:
            .end(.unsupported(challenge.flows))
        }
    }
}

/// What the sheet does with an answer.
package enum InteractiveAuthPromptOutcome: Sendable, Equatable {
    /// Send this reply.
    case reply(InteractiveAuthReply)
    /// Ask again with this request.
    case askAgain(UIAStageRequest)
    /// Open this page in the default browser, then ask with this request (the browser step opened, waiting for Done).
    case openPage(URL, UIAStageRequest)
    /// The challenge can never be finished from the sheet: cancel the operation and end it with this reason.
    case end(UIAImpasse)
}

/// The user's reply to a parked operation, carried by the `account.provideInteractiveAuth` command.
package enum InteractiveAuthReply: Sendable, Equatable, JSONCodable {
    /// Submit this stage answer.
    case submit(InteractiveAuthAttempt)
    /// The user cancelled: the intent is cancelled.
    case cancel

    /// Decodes `{"reply": "submit", "auth": {...}, "completedBefore": [...]}` or `{"reply": "cancel"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "reply") {
        case "submit":
            self = .submit(
                InteractiveAuthAttempt(
                    auth: try json.decode(UIAAuthData.self, at: "auth"),
                    completedBefore: try json.decode([AuthStageType].self, at: "completedBefore")))
        case "cancel":
            self = .cancel
        default:
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "account.interactiveAuth.reply")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .submit(let attempt):
            ["reply": "submit", "auth": attempt.auth.jsonValue(), "completedBefore": attempt.completedBefore.jsonValue()]
        case .cancel:
            ["reply": "cancel"]
        }
    }
}

/// Opens the page of a parked operation's browser step (an `m.oauth` account-management URL or a fallback page) in
/// the default browser (DESIGN 3.22.12, ES 1.4.5). The page cannot tell a native app it finished, so the sheet then
/// waits for the user's Done.
package protocol BrowserPageOpener: Sendable {
    /// Opens `url` in the default browser.
    func open(_ url: URL) async
}
