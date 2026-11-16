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

    /// Asks the account's `homeserver` to validate `address` for adding it to the account: a mail to an email address,
    /// a text to a phone number, in a new session (a fresh client secret, `send_attempt` 1).
    package func requestContactValidation(_ address: ContactAddress, at homeserver: HomeserverURL, trace: TraceID) async throws(NetworkFailure)
        -> ContactValidation
    {
        try await contactValidation(address, secret: ClientSecret.random(), attempt: 1, at: homeserver, trace: trace)
    }

    /// The sheet's Resend: asks `homeserver` again for `validation`'s address with the same client secret and a
    /// `send_attempt` one higher (`request_email_validation`, `request_msisdn_validation`: the server sends one new
    /// message and keeps the session).
    package func resend(_ validation: ContactValidation, at homeserver: HomeserverURL, trace: TraceID) async throws(NetworkFailure)
        -> ContactValidation
    {
        let next = validation.sendAttempt.addingReportingOverflow(1)
        return try await contactValidation(
            validation.address, secret: validation.session.clientSecret, attempt: next.overflow ? validation.sendAttempt : next.partialValue,
            at: homeserver, trace: trace)
    }

    /// One `requestToken` for `address` with `secret` and `attempt`.
    private func contactValidation(_ address: ContactAddress, secret: String, attempt: Int64, at homeserver: HomeserverURL, trace: TraceID)
        async throws(NetworkFailure) -> ContactValidation
    {
        let answer: RequestTokenResponse
        switch address {
        case .email(let email):
            answer = try await sender.send(
                RequestTokenTo3PIDEmail(request: RequestEmailValidation(clientSecret: secret, email: email, sendAttempt: attempt)),
                scope: .anonymous(homeserver), options: options(trace)
            ).value
        case .phone(let number):
            answer = try await sender.send(
                RequestTokenTo3PIDMSISDN(
                    request: RequestMsisdnValidation(clientSecret: secret, country: number.country, phoneNumber: number.number, sendAttempt: attempt)),
                scope: .anonymous(homeserver), options: options(trace)
            ).value
        }
        return ContactValidation(address: address, session: try ThreePidValidation(clientSecret: secret, answer: answer), sendAttempt: attempt)
    }

    /// "Forgot password" (`PasswordReset`): asks `homeserver` to mail a reset link or code to `address`
    /// (`POST /account/password/email/requestToken`, without a token since the user cannot sign in). An address
    /// no account holds is `M_THREEPID_NOT_FOUND`; a server that sends no mail answers with its code.
    ///
    /// `send` names the client secret and `send_attempt`: a fresh secret opens a new session; the same secret with the
    /// same attempt is a retry the server answers without sending again, and with a higher attempt it sends one new
    /// message and keeps the session (`request_email_validation`).
    package func passwordResetEmail(_ address: String, at homeserver: HomeserverURL, trace: TraceID, send: ResetSend = .fresh())
        async throws(NetworkFailure) -> ThreePidValidation
    {
        let answer = try await sender.send(
            RequestTokenToResetPasswordEmail(
                request: RequestEmailValidation(clientSecret: send.clientSecret, email: address, sendAttempt: send.attempt)),
            scope: .anonymous(homeserver), options: options(trace))
        return try ThreePidValidation(clientSecret: send.clientSecret, answer: answer.value)
    }

    /// "Forgot password" by phone: asks `homeserver` to text a reset code to `number`
    /// (`POST /account/password/msisdn/requestToken`). A server that does not offer it (tuwunel has no such
    /// route) is `.rejected(.unrecognized, status: 404)` or the code it chose.
    /// `send` as for the email (`request_msisdn_validation`).
    package func passwordResetPhone(_ number: PhoneNumber, at homeserver: HomeserverURL, trace: TraceID, send: ResetSend = .fresh())
        async throws(NetworkFailure) -> ThreePidValidation
    {
        let answer = try await sender.send(
            RequestTokenToResetPasswordMSISDN(
                request: RequestMsisdnValidation(
                    clientSecret: send.clientSecret, country: number.country, phoneNumber: number.number, sendAttempt: send.attempt)),
            scope: .anonymous(homeserver), options: options(trace))
        return try ThreePidValidation(clientSecret: send.clientSecret, answer: answer.value)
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

/// An email address or phone number the user adds to the account.
package enum ContactAddress: Sendable, Equatable {
    /// An email address, as typed.
    case email(String)
    /// A phone number.
    case phone(PhoneNumber)
}

/// The homeserver's validation of an address being added, as the settings sheet holds it until the address is added
/// or the user cancels: the address, the session the token request opened, and the `send_attempt` it was asked with.
package struct ContactValidation: Sendable, Equatable {
    /// The address.
    package let address: ContactAddress
    /// The validation session (its `submit_url` decides whether the user types a code or follows a link).
    package let session: ThreePidValidation
    /// The `send_attempt` of its latest token request.
    package let sendAttempt: Int64

    /// A validation of `address` in `session`, last asked with `sendAttempt`.
    package init(address: ContactAddress, session: ThreePidValidation, sendAttempt: Int64) {
        self.address = address
        self.session = session
        self.sendAttempt = sendAttempt
    }
}
