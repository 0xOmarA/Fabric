package import FabricAPI
package import FabricJSON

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

    /// What follows a challenge the server answered the latest attempt with: automatic stages are submitted at
    /// once; anything else, including a flow Fabric cannot complete, stage parameters the exchange stops on and a
    /// dummy stage the server keeps asking for, waits for the user, whose sheet shows the planner's step
    /// (`UIANextStep.unsupported` and `invalidParameters` among them, which only the user's cancel answers: nothing
    /// is submitted for them).
    package func receiving(_ challenge: UIAChallenge, in context: UIAContext) -> InteractiveAuthStep {
        if case .submitting(let previous) = self, case .dummy = previous.auth.stage, previous.completedBefore == challenge.completed {
            return .askUser(.awaitingUser(challenge))
        }
        var exchange = UIAExchange(context: context)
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
/// ```swift
/// let prompt = InteractiveAuthPrompt(challenge: challenge, context: context.interactiveAuth)
/// show(prompt.request)
/// let reply = prompt.reply(to: .password(Passphrase(typed)))
/// try await submitter.submit(Command(InteractiveAuthCommand(intent: id, kind: kind, reply: reply), ...))
/// ```
package struct InteractiveAuthPrompt: Sendable {
    /// The challenge the intent parked with.
    private let challenge: UIAChallenge
    /// The account's UIA context.
    private let context: UIAContext

    /// The prompt of `challenge`.
    package init(challenge: UIAChallenge, context: UIAContext) {
        self.challenge = challenge
        self.context = context
    }

    /// What the sheet shows: the planner's next step for the challenge.
    package var request: UIAStageRequest {
        UIAStageRequest(
            session: challenge.session, step: UIAPlanner.next(for: challenge, supported: .fabric, context: context),
            previousAttempt: challenge.stageError)
    }

    /// The reply for the user's `answer` to the request: the stage answer to submit, or a cancellation. An
    /// answer that does not fit the request asks again.
    package func reply(to answer: UIAAnswer) -> InteractiveAuthPromptOutcome {
        if case .cancel = answer {
            return .reply(.cancel)
        }
        var exchange = UIAExchange(context: context)
        switch exchange.receive(challenge) {
        case .ask:
            return outcome(of: exchange.answer(answer))
        case .submit, .openBrowser, .requestEmailToken, .requestPhoneToken, .submitPhoneCode, .stop:
            return .askAgain(request)
        }
    }

    /// The reply once the browser page of a browser stage (`m.oauth`, a fallback page) closed: the session
    /// alone, whose answer from the server is the only completion signal (ES 1.2.3).
    package func browserClosed() -> InteractiveAuthPromptOutcome {
        var exchange = UIAExchange(context: context)
        switch exchange.receive(challenge) {
        case .openBrowser:
            return outcome(of: exchange.browserClosed())
        case .submit, .ask, .requestEmailToken, .requestPhoneToken, .submitPhoneCode, .stop:
            return .askAgain(request)
        }
    }

    /// The outcome of the exchange's action after an answer.
    private func outcome(of action: UIAAction) -> InteractiveAuthPromptOutcome {
        switch action {
        case .submit(let auth):
            .reply(.submit(InteractiveAuthAttempt(auth: auth, completedBefore: challenge.completed)))
        case .ask(let again):
            .askAgain(again)
        case .stop:
            .reply(.cancel)
        case .openBrowser, .requestEmailToken, .requestPhoneToken, .submitPhoneCode:
            .askAgain(request)
        }
    }
}

/// What the sheet does with an answer.
package enum InteractiveAuthPromptOutcome: Sendable, Equatable {
    /// Send this reply.
    case reply(InteractiveAuthReply)
    /// Ask again with this request.
    case askAgain(UIAStageRequest)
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
