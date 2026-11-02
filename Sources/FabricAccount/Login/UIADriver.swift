internal import FabricAPI
internal import FabricCore

/// Runs one protected request of a sign-in flow through the UIA engine (EI 1.9): registration and login-token
/// generation, which the user waits for in the sign-in sheet, so no intent parks them.
///
/// It sends the request without `auth`, feeds each challenge to a `UIAExchange` and carries out the engine's
/// actions: automatic stages are submitted at once, user stages go to the `UIAResponder`, browser stages open
/// the `WebAuthenticator` with `.userDismissal` and resubmit with the session once the sheet closes, email
/// stages request their token through `emailTokens`, and phone stages request theirs and post the code through
/// `phone` (an operation without a phone source completes the phone stage in its fallback page). Any failure
/// other than a challenge abandons the exchange with that failure.
///
/// ```swift
/// let driver = UIADriver(
///     authenticator: browser, responder: sheet, emailTokens: RegistrationEmailTokens(...),
///     phone: .native(RegistrationPhoneTokens(...)))
/// let response = try await driver.run(context: context) { auth throws(NetworkFailure) in
///     try await sender.send(Register(request: RegisterRequest(auth: auth, ...)), scope: scope, options: options).value
/// }
/// ```
struct UIADriver: Sendable {
    /// The browser sheet for fallback and account-management pages.
    let authenticator: any WebAuthenticator
    /// The sheet that answers user stages.
    let responder: any UIAResponder
    /// Requests email validation tokens for the operation, when it supports email stages.
    let emailTokens: any UIAEmailTokens
    /// How the operation completes a phone stage.
    let phone: UIAPhoneSource

    /// Sends `attempt` until the server accepts it or the exchange is abandoned. The context's phone stage
    /// follows `phone`: native with a source, the fallback page without one.
    func run<Response: Sendable>(
        context: UIAContext, _ attempt: @escaping @Sendable (UIAAuthData?) async throws(NetworkFailure) -> Response
    ) async throws(UIAFailure) -> Response {
        let stage: PhoneStage =
            switch phone {
            case .native: .native
            case .fallbackPage: .fallbackPage
            }
        var exchange = UIAExchange(context: context.with(phone: stage))
        return try await send(nil, exchange: &exchange, attempt)
    }

    /// Sends `auth` and follows the engine until the request completes or the exchange stops.
    private func send<Response: Sendable>(
        _ auth: UIAAuthData?, exchange: inout UIAExchange,
        _ attempt: @escaping @Sendable (UIAAuthData?) async throws(NetworkFailure) -> Response
    ) async throws(UIAFailure) -> Response {
        let action: UIAAction
        do throws(NetworkFailure) {
            let response = try await attempt(auth)
            exchange.complete()
            return response
        } catch {
            switch error {
            case .interactiveAuthRequired(let challenge):
                action = exchange.receive(challenge)
            case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .rejected,
                .protocolViolation, .cancelled, .localFault:
                action = exchange.abandon(.failed(error))
            }
        }
        return try await follow(action, exchange: &exchange, attempt)
    }

    /// Carries out `action`.
    private func follow<Response: Sendable>(
        _ action: UIAAction, exchange: inout UIAExchange,
        _ attempt: @escaping @Sendable (UIAAuthData?) async throws(NetworkFailure) -> Response
    ) async throws(UIAFailure) -> Response {
        switch action {
        case .submit(let auth):
            return try await send(auth, exchange: &exchange, attempt)
        case .ask(let request):
            let answered = exchange.answer(await responder.respond(to: request))
            return try await follow(answered, exchange: &exchange, attempt)
        case .openBrowser(let url, _):
            do throws(WebAuthFailure) {
                _ = try await authenticator.authenticate(WebAuthRequest(url: url, completion: .userDismissal))
            } catch {
                let abandoned = exchange.abandon(.browser(error))
                return try await follow(abandoned, exchange: &exchange, attempt)
            }
            let resubmission = exchange.browserClosed()
            return try await follow(resubmission, exchange: &exchange, attempt)
        case .requestEmailToken(let address):
            let secret = ClientSecret.random()
            let next: UIAAction
            do throws(NetworkFailure) {
                let sid = try await emailTokens.requestToken(address: address, clientSecret: secret)
                next = exchange.emailValidationStarted(ThreePidValidation(sid: sid, clientSecret: secret))
            } catch {
                next = exchange.abandon(.failed(error))
            }
            return try await follow(next, exchange: &exchange, attempt)
        case .requestPhoneToken(let request):
            let next = exchange.phoneTokenRequested(await requestPhoneToken(request))
            return try await follow(next, exchange: &exchange, attempt)
        case .submitPhoneCode(let submission):
            let next = exchange.phoneCodeChecked(await submitPhoneCode(submission))
            return try await follow(next, exchange: &exchange, attempt)
        case .stop(let reason):
            throw .abandoned(reason)
        }
    }

    /// Sends the text `request` asks for: the first with a fresh client secret and `send_attempt` 1, a resend with
    /// the validation's secret and its next attempt, so the server sends another text for the same session.
    /// Without a phone source (never asked: the exchange then plans the fallback page) it answers as a server
    /// refusing the medium would, which leads to the same page.
    private func requestPhoneToken(_ request: PhoneTokenRequest) async -> PhoneTokenOutcome {
        guard case .native(let tokens) = phone else {
            return .failed(.rejected(.threepidMediumNotSupported, status: 400))
        }
        let number: PhoneNumber
        let secret: String
        let sendAttempt: Int64
        switch request {
        case .first(let typed):
            number = typed
            secret = ClientSecret.random()
            sendAttempt = 1
        case .resend(let pending):
            number = pending.number
            secret = pending.session.clientSecret
            sendAttempt = pending.nextSendAttempt
        }
        let answer: RequestTokenResponse
        do throws(NetworkFailure) {
            answer = try await tokens.requestToken(number: number, clientSecret: secret, sendAttempt: sendAttempt)
        } catch {
            return .failed(error)
        }
        guard let code = PhoneCodeDestination(submitURL: answer.submitUrl) else {
            return .unusableSubmitURL
        }
        let session = ThreePidValidation(sid: answer.sid, clientSecret: secret)
        return .sent(PhoneValidation(number: number, session: session, sendAttempt: sendAttempt, code: code))
    }

    /// Posts the code to its `submit_url`: `success: true` accepts it; `success: false` (servers before v1.18) and a
    /// definitive 4xx (`M_TOKEN_INCORRECT` and the session errors) refuse it, so the user types it again or asks
    /// for another text.
    private func submitPhoneCode(_ submission: SubmitValidationToken) async -> PhoneCodeVerdict {
        guard case .native(let tokens) = phone else {
            return .failed(.rejected(.threepidMediumNotSupported, status: 400))
        }
        do throws(NetworkFailure) {
            return try await tokens.submitCode(submission) ? .accepted : .incorrect(.forbidden)
        } catch {
            switch error {
            case .rejected(let kind, _):
                return .incorrect(kind)
            case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired,
                .protocolViolation, .cancelled, .localFault:
                return .failed(error)
            }
        }
    }
}

/// How an operation completes the `m.login.msisdn` stage.
enum UIAPhoneSource: Sendable {
    /// Natively, through this source of tokens (registration's `/register/msisdn/requestToken`).
    case native(any UIAPhoneTokens)
    /// In the stage's fallback page: the operation has no phone token request of its own.
    case fallbackPage
}

/// Requests the text message of an operation's `m.login.msisdn` stage and posts its code to the `submit_url` the
/// server named.
protocol UIAPhoneTokens: Sendable {
    /// Asks the server to text a token to `number` and returns its answer (the session ID and the optional
    /// `submit_url`).
    func requestToken(number: PhoneNumber, clientSecret: String, sendAttempt: Int64) async throws(NetworkFailure)
        -> RequestTokenResponse
    /// Posts the code at the submission's `submit_url` and returns whether it validated the number.
    func submitCode(_ submission: SubmitValidationToken) async throws(NetworkFailure) -> Bool
}

/// Requests the email validation token of an operation's `m.login.email.identity` stage
/// (`/register/email/requestToken` for registration).
protocol UIAEmailTokens: Sendable {
    /// Asks the server to mail a validation link to `address` and returns the validation session ID.
    func requestToken(address: String, clientSecret: String) async throws(NetworkFailure) -> String
}

/// The `client_secret` of a third-party validation: 32 characters from `[0-9a-zA-Z]`, within the spec's
/// `[0-9a-zA-Z.=_-]{1,255}`.
enum ClientSecret {
    /// A fresh secret from the system generator.
    static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return String((0..<32).compactMap { _ in alphabet.randomElement(using: &generator) })
    }
}
