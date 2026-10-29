package import FabricAPI
package import FabricCore

/// Validating an email address or phone number at the account's identity server, the step before binding it there
/// (identity-service-api.md "Establishing associations"; EI 1.37): "the client makes a request to the appropriate
/// `/requestToken` endpoint. The identity server then sends a validation token to the user, and the user provides the
/// token to the client. The client then provides the token to the appropriate `/submitToken` endpoint".
///
/// Every request goes through the account's identity session, so it carries the identity server's token (registering
/// first when needed) and handles its terms with the user at hand. Each request token opens a new session with a fresh
/// client secret (`send_attempt` 1); the session lives in the settings sheet until the user confirmed it, then goes
/// into the `account.administrativeContact` bind, which names the server it was opened at. The code a user types is
/// passed on unchanged ("Clients must pass the token through without modification").
///
/// ```swift
/// let validation = IdentityValidation(identity: session)
/// let opened = try await validation.requestEmail("alice@example.org", interaction: .user(sheet), trace: .random())
/// try await validation.submit("123456", for: opened, interaction: .user(sheet), trace: .random())
/// ```
package struct IdentityValidation: Sendable {
    /// The account's identity session.
    private let identity: any IdentityAccess

    /// Validation through `identity`.
    package init(identity: any IdentityAccess) {
        self.identity = identity
    }

    /// Asks the identity server to mail a validation link and code to `address`.
    package func requestEmail(_ address: String, interaction: IdentityInteraction, trace: TraceID) async throws(IdentityAccessFailure)
        -> IdentityValidationSession
    {
        let server = try await identity.credentials(interaction: interaction, trace: trace).server
        let secret = ClientSecret.random()
        let answer = try await identity.send(
            IdentityEmailRequestTokenV2(request: IdentityRequestEmailValidation(clientSecret: secret, email: address, sendAttempt: 1)),
            interaction: interaction, trace: trace)
        return IdentityValidationSession(contact: ValidatedContact(sid: answer.sid, clientSecret: secret), server: server, medium: .email)
    }

    /// Asks the identity server to text a validation code to `number`.
    package func requestPhone(_ number: PhoneNumber, interaction: IdentityInteraction, trace: TraceID) async throws(IdentityAccessFailure)
        -> IdentityValidationSession
    {
        let server = try await identity.credentials(interaction: interaction, trace: trace).server
        let secret = ClientSecret.random()
        let answer = try await identity.send(
            IdentityMsisdnRequestTokenV2(
                request: IdentityRequestMsisdnValidation(clientSecret: secret, country: number.country, phoneNumber: number.number, sendAttempt: 1)),
            interaction: interaction, trace: trace)
        return IdentityValidationSession(contact: ValidatedContact(sid: answer.sid, clientSecret: secret), server: server, medium: .msisdn)
    }

    /// Submits the code the user received for `session`, unchanged; `false` when the identity server did not accept it.
    package func submit(_ code: String, for session: IdentityValidationSession, interaction: IdentityInteraction, trace: TraceID)
        async throws(IdentityAccessFailure) -> Bool
    {
        switch session.medium {
        case .email:
            let body = IdentityEmailSubmitTokenPostV2Request(sid: session.contact.sid, clientSecret: session.contact.clientSecret, token: code)
            return try await identity.send(IdentityEmailSubmitTokenPostV2(request: body), interaction: interaction, trace: trace).success
        case .msisdn:
            let body = IdentityMsisdnSubmitTokenPostV2Request(sid: session.contact.sid, clientSecret: session.contact.clientSecret, token: code)
            return try await identity.send(IdentityMsisdnSubmitTokenPostV2(request: body), interaction: interaction, trace: trace).success
        }
    }
}

/// A validation session opened at an identity server, for its bind.
package struct IdentityValidationSession: Sendable, Equatable {
    /// The session's ID and the client secret it was opened with.
    package let contact: ValidatedContact
    /// The identity server it was opened at.
    package let server: IdentityServerURL
    /// What is validated.
    package let medium: ThreePidMedium

    /// A session of `contact` at `server` for `medium`.
    package init(contact: ValidatedContact, server: IdentityServerURL, medium: ThreePidMedium) {
        self.contact = contact
        self.server = server
        self.medium = medium
    }

    /// The bind of this session's address once the user confirmed it.
    package var binding: IdentityServerBinding {
        IdentityServerBinding(contact: contact, server: server)
    }
}
