package import FabricAPI
package import Foundation

/// The UIA engine (EI 1.9): one resumable, pure state machine over FabricAPI's `UIAPlanner`.
///
/// It performs no I/O. Its driver (`UIADriver` for sign-in flows, the parked intent of an operation elsewhere)
/// sends the protected request, feeds every 401 challenge to `receive(_:)` and carries out the returned
/// `UIAAction`: submit an `auth` object, ask the user, open a browser page and resubmit with the session once
/// it closes, or request an email token. Because the state and its context are plain values, a kill during
/// UIA resumes at the same session (or restarts cleanly when the server expired it, A10).
///
/// ```swift
/// var exchange = UIAExchange(context: UIAContext(homeserver: base, user: .user(name)))
/// switch exchange.receive(challenge) {
/// case .submit(let auth): try await register(auth)
/// case .ask(let request): exchange.answer(await responder.respond(to: request))
/// ...
/// }
/// ```
package struct UIAExchange: Sendable {
    /// Where the exchange is.
    package private(set) var state = UIAState.submitting(.initialRequest)
    /// The homeserver, the user, and any email validation already started.
    private var context: UIAContext
    /// The stages Fabric can complete.
    private let supported: SupportedAuthStages
    /// The last automatic submission, to notice a server that keeps asking for it.
    private var lastAutomatic = AutomaticSubmission.none

    /// A new exchange whose protected request is about to be sent without `auth`.
    package init(context: UIAContext, supported: SupportedAuthStages = .fabric) {
        self.context = context
        self.supported = supported
    }

    /// The server answered the latest submission with `challenge`; returns what to do next.
    package mutating func receive(_ challenge: UIAChallenge) -> UIAAction {
        state = .challenged(challenge)
        let step = UIAPlanner.next(for: challenge, supported: supported, context: context)
        let request = UIAStageRequest(session: challenge.session, step: step, previousAttempt: challenge.stageError)
        switch step {
        case .unsupported(let flows):
            return stop(.unsupported(flows))
        case .invalidParameters(let problem):
            return stop(.invalidParameters(problem))
        case .submitDummy:
            if case .dummy(let completedBefore) = lastAutomatic, completedBefore == challenge.completed {
                return stop(.noProgress(.dummy))
            }
            lastAutomatic = .dummy(completedBefore: challenge.completed)
            return submit(.dummy, kind: .stage(.dummy), session: challenge.session)
        case .completeInBrowser(let url, let stage):
            state = .awaitingStage(request)
            return .openBrowser(url, stage)
        case .collectPassword, .acceptTerms, .collectRegistrationToken, .collectEmailAddress, .awaitEmailValidation:
            state = .awaitingStage(request)
            return .ask(request)
        }
    }

    /// The user's `answer` to the pending stage request. An answer that does not fit the request asks again;
    /// an answer with no request pending ends the exchange as cancelled.
    package mutating func answer(_ answer: UIAAnswer) -> UIAAction {
        guard case .awaitingStage(let request) = state else {
            return stop(.cancelledByUser)
        }
        switch (request.step, answer) {
        case (_, .cancel):
            return stop(.cancelledByUser)
        case (.collectPassword(let identifier), .password(let password)):
            return submit(.password(identifier: identifier, password: password), kind: .stage(.password), session: request.session)
        case (.collectRegistrationToken, .registrationToken(let token)):
            return submit(.registrationToken(token), kind: .stage(.registrationToken), session: request.session)
        case (.acceptTerms, .acceptedTerms):
            return submit(.terms, kind: .stage(.terms), session: request.session)
        case (.collectEmailAddress, .emailAddress(let address)):
            return .requestEmailToken(address: address)
        case (.awaitEmailValidation(let validation), .emailConfirmed):
            let credentials = ThreePidCredentials(sid: validation.sid, clientSecret: validation.clientSecret)
            return submit(.emailIdentity(credentials), kind: .stage(.emailIdentity), session: request.session)
        case (.collectPassword, _), (.collectRegistrationToken, _), (.acceptTerms, _), (.collectEmailAddress, _),
            (.awaitEmailValidation, _), (.completeInBrowser, _), (.submitDummy, _), (.unsupported, _), (.invalidParameters, _):
            return .ask(request)
        }
    }

    /// The browser page of the pending stage closed: the server's own pages completed it (or not), so the
    /// request is resubmitted with the session alone and the server's answer decides.
    package mutating func browserClosed() -> UIAAction {
        guard case .awaitingStage(let request) = state else {
            return stop(.cancelledByUser)
        }
        return submit(.sessionOnly, kind: .sessionOnly, session: request.session)
    }

    /// The executor requested a validation token for the address the user gave; the user is now asked to
    /// follow the link, then the stage is submitted with the validation's credentials.
    package mutating func emailValidationStarted(_ validation: ThreePidValidation) -> UIAAction {
        context = UIAContext(homeserver: context.homeserver, user: context.user, pendingEmail: validation)
        guard case .awaitingStage(let request) = state else {
            return stop(.cancelledByUser)
        }
        let waiting = UIAStageRequest(session: request.session, step: .awaitEmailValidation(validation), previousAttempt: .none)
        state = .awaitingStage(waiting)
        return .ask(waiting)
    }

    /// The protected request succeeded.
    package mutating func complete() {
        state = .completed
    }

    /// The protected request, a token request or the browser failed for a reason other than UIA.
    package mutating func abandon(_ reason: UIAAbandonment) -> UIAAction {
        stop(reason)
    }

    /// Moves to `submitting` and returns the `auth` object to send.
    private mutating func submit(_ stage: UIAStageSubmission, kind: UIAStageKind, session: UIASessionID?) -> UIAAction {
        state = .submitting(kind)
        switch kind {
        case .stage(.dummy): break
        case .initialRequest, .stage, .sessionOnly: lastAutomatic = .none
        }
        return .submit(UIAAuthData(session: session, stage: stage))
    }

    /// Moves to `abandoned`.
    private mutating func stop(_ reason: UIAAbandonment) -> UIAAction {
        state = .abandoned(reason)
        return .stop(reason)
    }
}

/// What the driver of an exchange does next.
package enum UIAAction: Sendable, Equatable {
    /// Send the protected request again with this `auth` object.
    case submit(UIAAuthData)
    /// Ask the user, then pass the answer to `answer(_:)`.
    case ask(UIAStageRequest)
    /// Open this page in the browser sheet with `.userDismissal`, then call `browserClosed()`.
    case openBrowser(URL, BrowserStage)
    /// Request a validation token for this address, then call `emailValidationStarted(_:)`.
    case requestEmailToken(address: String)
    /// The exchange is over without completing.
    case stop(UIAAbandonment)
}

/// The last automatic submission of an exchange.
private enum AutomaticSubmission: Sendable {
    /// None since the last user-answered stage.
    case none
    /// `m.login.dummy`, sent when the server had completed these stages.
    case dummy(completedBefore: [AuthStageType])
}
