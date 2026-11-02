package import FabricAPI
package import Foundation

/// The UIA engine (EI 1.9): one resumable, pure state machine over FabricAPI's `UIAPlanner`.
///
/// It performs no I/O. Its driver (`UIADriver` for sign-in flows, the parked intent of an operation elsewhere)
/// sends the protected request, feeds every 401 challenge to `receive(_:)` and carries out the returned
/// `UIAAction`: submit an `auth` object, ask the user, open a browser page and resubmit with the session once
/// it closes, request an email or phone token, or post a text message's code to its `submit_url`. Because the
/// state and its context are plain values, a kill during UIA resumes at the same session (or restarts cleanly
/// when the server expired it, A10).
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
    /// The homeserver, the user, any email validation already started and how the phone stage completes.
    private var context: UIAContext
    /// The challenge of the latest `receive(_:)`, planned again when the phone stage moves to its fallback page.
    private var challenge: UIAChallenge?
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
        self.challenge = challenge
        let step = UIAPlanner.next(for: challenge, supported: supported, context: context)
        let request = UIAStageRequest(session: challenge.session, step: step, previousAttempt: challenge.stageError)
        switch step {
        case .unsupported(let flows):
            return stop(.unsupported(flows))
        case .invalidParameters(let problem):
            return stop(.invalidParameters(problem))
        case .submitDummy:
            return automatic(.dummy, stage: .dummy, challenge: challenge)
        case .submitTerms:
            return automatic(.terms, stage: .terms, challenge: challenge)
        case .completeInBrowser(let url, let stage):
            state = .awaitingStage(request)
            return .openBrowser(url, stage)
        case .collectPassword, .acceptTerms, .collectRegistrationToken, .collectEmailAddress, .awaitEmailValidation,
            .collectPhoneNumber, .awaitPhoneValidation:
            state = .awaitingStage(request)
            return .ask(request)
        }
    }

    /// The user's `answer` to the pending stage request. An answer that does not fit the request asks again;
    /// an answer with no request pending ends the exchange as cancelled. A browser step pending after `receive`
    /// (`openBrowser`) takes Continue in Browser, which opens its page, and Done, which resubmits as
    /// `browserClosed()` does: a parked operation's sheet answers its browser steps this way.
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
        case (.collectPhoneNumber, .phoneNumber(let number)):
            return .requestPhoneToken(.first(number))
        case (.awaitPhoneValidation(let pending), .resendPhoneCode):
            return .requestPhoneToken(.resend(pending))
        case (.awaitPhoneValidation(let pending), .phoneCode(let code)):
            switch pending.code {
            case .submitURL: return .submitPhoneCode(code, pending.session)
            case .serverValidates: return .ask(request)
            }
        case (.awaitPhoneValidation(let pending), .phoneConfirmed):
            switch pending.code {
            case .serverValidates: return submitPhone(pending, session: request.session)
            case .submitURL: return .ask(request)
            }
        case (.completeInBrowser(let url, let stage), .openBrowserPage):
            return .openBrowser(url, stage)
        case (.completeInBrowser, .browserFinished):
            return browserClosed()
        case (.collectPassword, _), (.collectRegistrationToken, _), (.acceptTerms, _), (.collectEmailAddress, _),
            (.awaitEmailValidation, _), (.collectPhoneNumber, _), (.awaitPhoneValidation, _), (.completeInBrowser, _),
            (.submitDummy, _), (.submitTerms, _), (.unsupported, _), (.invalidParameters, _):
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
        context = context.with(pendingEmail: validation)
        guard case .awaitingStage(let request) = state else {
            return stop(.cancelledByUser)
        }
        let waiting = UIAStageRequest(session: request.session, step: .awaitEmailValidation(validation), previousAttempt: .none)
        state = .awaitingStage(waiting)
        return .ask(waiting)
    }

    /// The executor requested (or re-requested) a phone token. A text that went out asks for its code (or the
    /// user's word that they followed it). A number the server refuses, because another account holds it
    /// (`M_THREEPID_IN_USE`) or it does not allow it (`M_THREEPID_DENIED`), asks for a number again with the refusal
    /// attached (DESIGN 3.22.12), so the user can enter another. A server that refuses the medium
    /// (`M_THREEPID_MEDIUM_NOT_SUPPORTED`) or names a `submit_url` that is malformed or on a host `ValidationHosts`
    /// does not admit moves the stage to its fallback page. The stage never dead-ends; any other failure abandons.
    package mutating func phoneTokenRequested(_ outcome: PhoneTokenOutcome) -> UIAAction {
        guard case .awaitingStage(let request) = state, let challenge else {
            return stop(.cancelledByUser)
        }
        switch outcome {
        case .sent(let validation):
            context = context.with(phone: .validating(validation))
            let waiting = UIAStageRequest(session: request.session, step: .awaitPhoneValidation(validation), previousAttempt: .none)
            state = .awaitingStage(waiting)
            return .ask(waiting)
        case .failed(.rejected(let refusal, _)) where refusal == .threepidInUse || refusal == .threepidDenied:
            context = context.with(phone: .native)
            let again = UIAStageRequest(session: request.session, step: .collectPhoneNumber, previousAttempt: .rejected(refusal))
            state = .awaitingStage(again)
            return .ask(again)
        case .unusableSubmitURL, .failed(.rejected(.threepidMediumNotSupported, _)):
            context = context.with(phone: .fallbackPage)
            return receive(challenge)
        case .failed(let failure):
            return stop(.failed(failure))
        }
    }

    /// The code the user typed was submitted (`ValidationTokens.submit(token:for:hosts:trace:)`), with the typed
    /// outcomes of every code submission: an accepted code submits the stage with the validation's credentials; a
    /// wrong code (`M_THREEPID_AUTH_FAILED` attached) or too many attempts (`M_LIMIT_EXCEEDED` attached) asks for the
    /// code again; an ended validation session asks for a number again (`M_THREEPID_AUTH_FAILED` attached), whose
    /// token request opens a new one; a `submit_url` the host check refused at send time sent nothing and moves the
    /// stage to its fallback page; a session without a `submit_url` sent nothing and asks again for the user's word.
    package mutating func phoneCodeChecked(_ submission: TokenSubmission) -> UIAAction {
        guard case .awaitingStage(let request) = state, case .awaitPhoneValidation(let pending) = request.step, let challenge else {
            return stop(.cancelledByUser)
        }
        switch submission {
        case .validated:
            return submitPhone(pending, session: request.session)
        case .validatesByLink:
            return .ask(request)
        case .wrongCode:
            return askAgain(UIAStageRequest(session: request.session, step: request.step, previousAttempt: .rejected(.threepidAuthFailed)))
        case .tooManyAttempts:
            let limited = StageError.rejected(.limitExceeded(retryAfter: .notGiven))
            return askAgain(UIAStageRequest(session: request.session, step: request.step, previousAttempt: limited))
        case .sessionExpired:
            context = context.with(phone: .native)
            return askAgain(UIAStageRequest(session: request.session, step: .collectPhoneNumber, previousAttempt: .rejected(.threepidAuthFailed)))
        case .untrustedSubmitURL:
            context = context.with(phone: .fallbackPage)
            return receive(challenge)
        }
    }

    /// The protected request succeeded.
    package mutating func complete() {
        state = .completed
    }

    /// The protected request, a token request or the browser failed for a reason other than UIA.
    package mutating func abandon(_ reason: UIAAbandonment) -> UIAAction {
        stop(reason)
    }

    /// Submits the `m.login.msisdn` stage with the credentials of `pending`: the session ID and the client secret
    /// the token request used (no identity server was named, so neither is `id_server`).
    private mutating func submitPhone(_ pending: PhoneValidation, session: UIASessionID?) -> UIAAction {
        let credentials = ThreePidCredentials(sid: pending.session.sid, clientSecret: pending.session.clientSecret)
        return submit(.msisdn(credentials), kind: .stage(.msisdn), session: session)
    }

    /// Submits a stage Fabric answers without asking (`m.login.dummy`, or `m.login.terms` whose policies are empty),
    /// or stops with `noProgress` when the server asks for the same stage again without completing anything since,
    /// so an automatic answer is never sent in a loop.
    private mutating func automatic(_ submission: UIAStageSubmission, stage: AuthStageType, challenge: UIAChallenge) -> UIAAction {
        let sent = AutomaticSubmission.stage(stage, completedBefore: challenge.completed)
        if lastAutomatic == sent {
            return stop(.noProgress(stage))
        }
        let action = submit(submission, kind: .stage(stage), session: challenge.session)
        lastAutomatic = sent
        return action
    }

    /// Moves to `submitting` and returns the `auth` object to send; `automatic(_:stage:challenge:)` records an
    /// automatic submission after it.
    private mutating func submit(_ stage: UIAStageSubmission, kind: UIAStageKind, session: UIASessionID?) -> UIAAction {
        state = .submitting(kind)
        lastAutomatic = .none
        return .submit(UIAAuthData(session: session, stage: stage))
    }

    /// Moves to `awaitingStage` with `request` and asks it.
    private mutating func askAgain(_ request: UIAStageRequest) -> UIAAction {
        state = .awaitingStage(request)
        return .ask(request)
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
    /// Request a phone token as this says, then call `phoneTokenRequested(_:)`.
    case requestPhoneToken(PhoneTokenRequest)
    /// Submit the code the user typed for this validation to its `submit_url` through
    /// `ValidationTokens.submit(token:for:hosts:trace:)`, which admits the host first, then call
    /// `phoneCodeChecked(_:)`.
    case submitPhoneCode(ValidationCode, ThreePidValidation)
    /// The exchange is over without completing.
    case stop(UIAAbandonment)
}

/// The last automatic submission of an exchange.
private enum AutomaticSubmission: Sendable, Equatable {
    /// None since the last user-answered stage.
    case none
    /// This stage (`m.login.dummy`, or `m.login.terms` without policies), sent when the server had completed these
    /// stages.
    case stage(AuthStageType, completedBefore: [AuthStageType])
}

/// Which text message a phone token request asks for.
package enum PhoneTokenRequest: Sendable, Equatable {
    /// The first text to this number: a fresh client secret and `send_attempt` 1.
    case first(PhoneNumber)
    /// The text of this validation again: its number and client secret, and its next `send_attempt`.
    case resend(PhoneValidation)
}

/// What became of a phone token request.
package enum PhoneTokenOutcome: Sendable, Equatable {
    /// The server sent the text.
    case sent(PhoneValidation)
    /// The server sent it but named a `submit_url` Fabric does not send a code to: malformed, or on a host
    /// `ValidationHosts` does not admit.
    case unusableSubmitURL
    /// The request failed.
    case failed(NetworkFailure)
}
