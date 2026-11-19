internal import FabricAPI
internal import FabricCore
internal import Foundation

/// Runs one protected request of a sign-in flow through the UIA engine (EI 1.9): registration and login-token
/// generation, which the user waits for in the sign-in sheet, so no intent parks them.
///
/// It sends the request without `auth`, feeds each challenge to a `UIAExchange` and carries out the engine's
/// actions: automatic stages are submitted at once, user stages go to the `UIAResponder`, and browser stages use
/// the Settings page opener when supplied or a `WebAuthenticator` sheet that resubmits when it closes. Email
/// stages request their token through `emailTokens`, and phone stages request theirs and submit the code through
/// `phone` (an operation without a phone source completes the phone stage in its fallback page). A phone source
/// names the `ValidationHosts` its codes may go to: a `submit_url` they do not admit moves the stage to its fallback
/// page when the token answer arrives, and the submission checks again before it sends. Any failure other than a
/// challenge abandons the exchange with that failure.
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

    /// When supplied by Settings, let its authentication sheet lead the user through the browser step.
    var pageOpener: (any BrowserPageOpener)? = nil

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
                if let pageOpener, case .openBrowser(let url, _) = action, case .awaitingStage(let request) = exchange.state {
                    let repeated = auth?.stage == .sessionOnly && auth?.session == request.session
                    let next = await browserStep(
                        request.with(browser: repeated ? .unconfirmed : .toOpen), at: url, through: pageOpener, exchange: &exchange)
                    return try await follow(next, exchange: &exchange, attempt)
                }
            case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .rejected,
                .protocolViolation, .cancelled, .localFault:
                action = exchange.abandon(.failed(error))
            }
        }
        return try await follow(action, exchange: &exchange, attempt)
    }

    /// Runs Continue in Browser and Done through the Settings responder before resubmitting the session.
    private func browserStep(
        _ request: UIAStageRequest, at url: URL, through opener: any BrowserPageOpener, exchange: inout UIAExchange
    ) async -> UIAAction {
        guard case .openBrowserPage = await responder.respond(to: request) else {
            return exchange.abandon(.cancelledByUser)
        }
        await opener.open(url)
        guard case .browserFinished = await responder.respond(to: request.with(browser: .opened)) else {
            return exchange.abandon(.cancelledByUser)
        }
        return exchange.browserClosed()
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
                next = exchange.emailValidationStarted(try await emailTokens.requestToken(address: address, clientSecret: secret))
            } catch {
                next = exchange.abandon(.failed(error))
            }
            return try await follow(next, exchange: &exchange, attempt)
        case .requestPhoneToken(let request):
            let next = exchange.phoneTokenRequested(await requestPhoneToken(request))
            return try await follow(next, exchange: &exchange, attempt)
        case .submitPhoneCode(let code, let validation):
            let next: UIAAction
            do throws(NetworkFailure) {
                next = exchange.phoneCodeChecked(try await submitPhoneCode(code, for: validation))
            } catch {
                next = exchange.abandon(.failed(error))
            }
            return try await follow(next, exchange: &exchange, attempt)
        case .stop(let reason):
            throw .abandoned(reason)
        }
    }

    /// Sends the text `request` asks for: the first with a fresh client secret and `send_attempt` 1, a resend with
    /// the validation's secret and its next attempt, so the server sends another text for the same session. The
    /// answer becomes the session (`ThreePidValidation(clientSecret:answer:)`, the one holder of its `submit_url`); a
    /// `submit_url` that is malformed or on a host the source's `ValidationHosts` does not admit is
    /// `.unusableSubmitURL`, which leads to the stage's fallback page. Without a phone source (never asked: the
    /// exchange then plans the fallback page) it answers as a server refusing the medium would, which leads to the
    /// same page.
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
        let session: ThreePidValidation
        do throws(NetworkFailure) {
            session = try ThreePidValidation(clientSecret: secret, answer: answer)
        } catch {
            return .unusableSubmitURL
        }
        if let url = session.submitURL, !tokens.hosts.admits(url) {
            return .unusableSubmitURL
        }
        return .sent(PhoneValidation(number: number, session: session, sendAttempt: sendAttempt))
    }

    /// Submits the code for `validation` through the phone source, which goes through
    /// `ValidationTokens.submit(token:for:hosts:trace:)` and so admits the host again immediately before it sends.
    /// Without a phone source (never asked: the exchange then plans the fallback page) it fails as a server refusing
    /// the medium would.
    private func submitPhoneCode(_ code: ValidationCode, for validation: ThreePidValidation) async throws(NetworkFailure) -> TokenSubmission {
        guard case .native(let tokens) = phone else {
            throw .rejected(.threepidMediumNotSupported, status: 400)
        }
        return try await tokens.submitCode(code, for: validation)
    }
}

/// How an operation completes the `m.login.msisdn` stage.
enum UIAPhoneSource: Sendable {
    /// Natively, through this source of tokens (registration's `/register/msisdn/requestToken`).
    case native(any UIAPhoneTokens)
    /// In the stage's fallback page: the operation has no phone token request of its own.
    case fallbackPage
}

/// Requests the text message of an operation's `m.login.msisdn` stage and submits its code to the `submit_url` the
/// server named, on the hosts it admits.
protocol UIAPhoneTokens: Sendable {
    /// The hosts a code of this operation may go to: the homeserver, its declared identity server and its issuer
    /// (`ValidationHosts(profile)` of the discovered or stored profile).
    var hosts: ValidationHosts { get }
    /// Asks the server to text a token to `number` and returns its answer (the session ID and the optional
    /// `submit_url`).
    func requestToken(number: PhoneNumber, clientSecret: String, sendAttempt: Int64) async throws(NetworkFailure)
        -> RequestTokenResponse
    /// Submits `code` for `validation` through `ValidationTokens.submit(token:for:hosts:trace:)` on `hosts`: typed
    /// outcomes for the server's answers, nothing sent to a host `hosts` does not admit, other failures thrown.
    func submitCode(_ code: ValidationCode, for validation: ThreePidValidation) async throws(NetworkFailure) -> TokenSubmission
}

/// Requests the email validation token of an operation's `m.login.email.identity` stage
/// (`/register/email/requestToken` for registration).
protocol UIAEmailTokens: Sendable {
    /// Asks the server to mail a validation link to `address` and returns the validation session it opened, with
    /// the answer's `submit_url` when it named one.
    func requestToken(address: String, clientSecret: String) async throws(NetworkFailure) -> ThreePidValidation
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
