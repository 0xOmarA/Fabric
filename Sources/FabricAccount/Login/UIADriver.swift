internal import FabricAPI
internal import FabricCore

/// Runs one protected request of a sign-in flow through the UIA engine (EI 1.9): registration and login-token
/// generation, which the user waits for in the sign-in sheet, so no intent parks them.
///
/// It sends the request without `auth`, feeds each challenge to a `UIAExchange` and carries out the engine's
/// actions: automatic stages are submitted at once, user stages go to the `UIAResponder`, browser stages open
/// the `WebAuthenticator` with `.userDismissal` and resubmit with the session once the sheet closes, and email
/// stages request their token through `emailTokens`. Any failure other than a challenge abandons the exchange
/// with that failure.
///
/// ```swift
/// let driver = UIADriver(authenticator: browser, responder: sheet, emailTokens: RegistrationEmailTokens(...))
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

    /// Sends `attempt` until the server accepts it or the exchange is abandoned.
    func run<Response: Sendable>(
        context: UIAContext, _ attempt: @escaping @Sendable (UIAAuthData?) async throws(NetworkFailure) -> Response
    ) async throws(UIAFailure) -> Response {
        var exchange = UIAExchange(context: context)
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
        case .stop(let reason):
            throw .abandoned(reason)
        }
    }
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
