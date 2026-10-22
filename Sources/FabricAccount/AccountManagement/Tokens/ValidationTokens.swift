package import FabricAPI
package import FabricCore

/// The validation-token requests of account management (EI 1.34; `administrative_contact.yaml`,
/// `password_management.yaml`) and the submission of the code they send: the homeserver mails a link to an
/// address, or texts or mails a code, and the session it opens is what a later request presents (`sid` with the
/// client secret Fabric chose).
///
/// Each request opens a new validation session with a fresh client secret (`send_attempt` 1), so it is a
/// non-idempotent request that the coordinator never repeats on its own; the user asks again from the sheet when
/// nothing arrived. Nothing is stored: the session lives in the sheet until the user followed the link or Fabric
/// submitted the code (`submit(token:for:hosts:trace:)`), then goes into the request that needs it (an
/// `account.administrativeContact` add, or the password reset's `m.login.email.identity` or `m.login.msisdn`
/// stage).
///
/// ```swift
/// let tokens = ValidationTokens(sender: coordinator)
/// let validation = try await tokens.contactPhone(number, at: homeserver, trace: .random())
/// // the user types the texted code:
/// if try await tokens.submit(token: code, for: validation, hosts: hosts, trace: .random()) == .validated {
///     try submitter.submit(try Command(ThreePidCommand(.add(ValidatedContact(validation))), lane: .serial(.accountSecurity), origin: .ui))
/// }
/// ```
package struct ValidationTokens: Sendable {
    /// The request coordinator.
    private let sender: any RequestSender
    /// What a request does while the Mac is offline.
    private let whenOffline: OfflineBehavior

    /// Requests through `sender` that wait for a network path (the signed-in settings sheet).
    package init(sender: any RequestSender) {
        self.init(sender: sender, whenOffline: .waitForPath)
    }

    /// Requests through `sender` that behave as `whenOffline` says; the sign-in sheet's password reset fails at
    /// once offline, like every sign-in request, so the sheet never hangs.
    package init(sender: any RequestSender, whenOffline: OfflineBehavior) {
        self.sender = sender
        self.whenOffline = whenOffline
    }

    /// Asks the account's `homeserver` to send a validation for adding `address` to the account
    /// (`POST /account/3pid/email/requestToken`, which the specification serves without a token). An address
    /// another account already holds is `M_THREEPID_IN_USE`; a server that sends no mail answers with its code.
    package func contactEmail(_ address: String, at homeserver: HomeserverURL, trace: TraceID) async throws(NetworkFailure)
        -> ThreePidValidation
    {
        let secret = ClientSecret.random()
        let answer = try await sender.send(
            RequestTokenTo3PIDEmail(request: RequestEmailValidation(clientSecret: secret, email: address, sendAttempt: 1)),
            scope: .anonymous(homeserver), options: options(trace))
        return try ThreePidValidation(clientSecret: secret, answer: answer.value)
    }

    /// Asks the account's `homeserver` to text a validation code for adding `number` to the account
    /// (`POST /account/3pid/msisdn/requestToken`). A server without an SMS sender answers with its code.
    package func contactPhone(_ number: PhoneNumber, at homeserver: HomeserverURL, trace: TraceID) async throws(NetworkFailure)
        -> ThreePidValidation
    {
        let secret = ClientSecret.random()
        let answer = try await sender.send(
            RequestTokenTo3PIDMSISDN(
                request: RequestMsisdnValidation(clientSecret: secret, country: number.country, phoneNumber: number.number, sendAttempt: 1)),
            scope: .anonymous(homeserver), options: options(trace))
        return try ThreePidValidation(clientSecret: secret, answer: answer.value)
    }

    /// "Forgot password" (`PasswordReset`): asks `homeserver` to mail a reset link or code to `address`
    /// (`POST /account/password/email/requestToken`, without a token since the user cannot sign in). An address
    /// no account holds is `M_THREEPID_NOT_FOUND`; a server that sends no mail answers with its code.
    package func passwordResetEmail(_ address: String, at homeserver: HomeserverURL, trace: TraceID) async throws(NetworkFailure)
        -> ThreePidValidation
    {
        let secret = ClientSecret.random()
        let answer = try await sender.send(
            RequestTokenToResetPasswordEmail(request: RequestEmailValidation(clientSecret: secret, email: address, sendAttempt: 1)),
            scope: .anonymous(homeserver), options: options(trace))
        return try ThreePidValidation(clientSecret: secret, answer: answer.value)
    }

    /// "Forgot password" by phone: asks `homeserver` to text a reset code to `number`
    /// (`POST /account/password/msisdn/requestToken`). A server that does not offer it (tuwunel has no such
    /// route) is `.rejected(.unrecognized, status: 404)` or the code it chose.
    package func passwordResetPhone(_ number: PhoneNumber, at homeserver: HomeserverURL, trace: TraceID) async throws(NetworkFailure)
        -> ThreePidValidation
    {
        let secret = ClientSecret.random()
        let answer = try await sender.send(
            RequestTokenToResetPasswordMSISDN(
                request: RequestMsisdnValidation(clientSecret: secret, country: number.country, phoneNumber: number.number, sendAttempt: 1)),
            scope: .anonymous(homeserver), options: options(trace))
        return try ThreePidValidation(clientSecret: secret, answer: answer.value)
    }

    /// Submits the code the user typed for `validation` to the `submit_url` its token request named
    /// (`request_token_response.yaml`), with no access token and the code byte for byte as typed.
    ///
    /// Without a `submit_url` nothing is sent and the answer is `.validatesByLink`: the server validates without
    /// Fabric (the user follows the link). A `submit_url` outside `hosts` (the homeserver, its declared identity
    /// server and its authorisation server, ES 1.4.3) is never contacted, so a code meant for the user's server
    /// cannot be sent anywhere else. The server's refusals are typed outcomes; every other failure is thrown.
    package func submit(token: ValidationCode, for validation: ThreePidValidation, hosts: ValidationHosts, trace: TraceID)
        async throws(NetworkFailure) -> TokenSubmission
    {
        guard let url = validation.submitURL else {
            return .validatesByLink
        }
        guard hosts.admits(url) else {
            return .untrustedSubmitURL(url)
        }
        let request = SubmitValidationToken(endpoint: url, request: token.submission(for: validation))
        do throws(NetworkFailure) {
            let answer = try await sender.send(request, scope: .anonymous(hosts.homeserver), options: options(trace))
            return answer.value.success ? .validated : .wrongCode
        } catch {
            guard let refusal = TokenSubmission(refusal: error) else {
                throw error
            }
            return refusal
        }
    }

    /// User-initiated requests.
    private func options(_ trace: TraceID) -> SendOptions {
        SendOptions(priority: .userInitiated, whenOffline: whenOffline, trace: trace)
    }
}

/// A phone number as the user typed it, with the country it is to be read in.
package struct PhoneNumber: Sendable, Equatable {
    /// The two-letter ISO-3166-1 alpha-2 country code that `number` is parsed as if dialled from.
    package let country: String
    /// The number.
    package let number: String

    /// A number read in `country`.
    package init(country: String, number: String) {
        self.country = country
        self.number = number
    }
}
