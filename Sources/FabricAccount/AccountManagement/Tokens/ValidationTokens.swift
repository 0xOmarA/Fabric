package import FabricAPI
package import FabricCore

/// The validation-token requests of account management (EI 3.1; `administrative_contact.yaml`,
/// `password_management.yaml`): the homeserver mails a link to an address, or texts a code to a number, and the
/// session it opens is what a later request presents (`sid` with the client secret Fabric chose).
///
/// Each request opens a new validation session with a fresh client secret (`send_attempt` 1), so it is a
/// non-idempotent request that the coordinator never repeats on its own; the user
/// asks again from the sheet when no mail arrived. Nothing is stored: the session lives in the sheet until the
/// user confirms they followed the link, then goes into the request that needs it (an `account.administrativeContact`
/// add, or the password reset's `m.login.email.identity` stage).
///
/// ```swift
/// let contact = try await ValidationTokens(sender: coordinator).contactEmail("alice@example.org", at: homeserver, trace: .random())
/// // the user follows the link, then:
/// try submitter.submit(try Command(ThreePidCommand(.add(contact)), lane: .serial(.accountSecurity), origin: .ui))
/// ```
package struct ValidationTokens: Sendable {
    /// The request coordinator.
    private let sender: any RequestSender

    /// Requests through `sender`.
    package init(sender: any RequestSender) {
        self.sender = sender
    }

    /// Asks the account's `homeserver` to mail a validation link for adding `address` to the account
    /// (`POST /account/3pid/email/requestToken`, which the specification serves without a token). An address
    /// another account already holds is `M_THREEPID_IN_USE`; a server that sends no mail answers with its code.
    package func contactEmail(_ address: String, at homeserver: HomeserverURL, trace: TraceID) async throws(NetworkFailure)
        -> ValidatedContact
    {
        let secret = ClientSecret.random()
        let answer = try await sender.send(
            RequestTokenTo3PIDEmail(request: RequestEmailValidation(clientSecret: secret, email: address, sendAttempt: 1)),
            scope: .anonymous(homeserver), options: Self.options(trace))
        return ValidatedContact(sid: answer.value.sid, clientSecret: secret)
    }

    /// Asks the account's `homeserver` to text a validation code for adding `number` to the account
    /// (`POST /account/3pid/msisdn/requestToken`). A server without an SMS sender answers with its code.
    package func contactPhone(_ number: PhoneNumber, at homeserver: HomeserverURL, trace: TraceID) async throws(NetworkFailure)
        -> ValidatedContact
    {
        let secret = ClientSecret.random()
        let answer = try await sender.send(
            RequestTokenTo3PIDMSISDN(
                request: RequestMsisdnValidation(clientSecret: secret, country: number.country, phoneNumber: number.number, sendAttempt: 1)),
            scope: .anonymous(homeserver), options: Self.options(trace))
        return ValidatedContact(sid: answer.value.sid, clientSecret: secret)
    }

    /// "Forgot password" (ES UI): asks `homeserver` to mail a reset link to `address`
    /// (`POST /account/password/email/requestToken`, without a token since the user cannot sign in). An address
    /// no account holds is `M_THREEPID_NOT_FOUND`; a server that sends no mail answers with its code.
    package func passwordResetEmail(_ address: String, at homeserver: HomeserverURL, trace: TraceID) async throws(NetworkFailure)
        -> ThreePidValidation
    {
        let secret = ClientSecret.random()
        let answer = try await sender.send(
            RequestTokenToResetPasswordEmail(request: RequestEmailValidation(clientSecret: secret, email: address, sendAttempt: 1)),
            scope: .anonymous(homeserver), options: Self.options(trace))
        return ThreePidValidation(sid: answer.value.sid, clientSecret: secret)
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
            scope: .anonymous(homeserver), options: Self.options(trace))
        return ThreePidValidation(sid: answer.value.sid, clientSecret: secret)
    }

    /// User-initiated requests.
    private static func options(_ trace: TraceID) -> SendOptions {
        SendOptions(priority: .userInitiated, trace: trace)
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
