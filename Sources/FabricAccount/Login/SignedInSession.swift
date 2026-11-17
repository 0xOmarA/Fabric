package import FabricAPI
package import FabricCore

/// What a successful sign-in produced, before any store exists (EI 1.9): the device the server created, the
/// API that issued its tokens (with the OAuth session persisted for offline refresh, C58) and the tokens with
/// their issue instant on the homeserver clock.
///
/// Account creation (`AccountCreation`) turns it into a registry row, a sealing key and a store whose creation
/// transaction writes `credentials` from `credentials`.
///
/// ```swift
/// let session = try await flows.signIn(user: .user("alice"), password: password, on: profile)
/// let account = try await creation.create(for: session)
/// ```
package struct SignedInSession: Sendable, Equatable {
    /// The homeserver base URL the session belongs to.
    package let homeserver: HomeserverURL
    /// The signed-in user, as the server named it.
    package let userId: UserId
    /// The device the server created (legacy) or confirmed (OAuth, from the client-chosen scope).
    package let deviceId: DeviceId
    /// The API that issued the tokens.
    package let api: CredentialAPI
    /// The tokens.
    package let tokens: IssuedTokens
    /// How the user signed in: with a password (a password login or a registration), or without one (DESIGN 3.24.2).
    package let signIn: SignInMethod

    /// A session of the given parts.
    package init(homeserver: HomeserverURL, userId: UserId, deviceId: DeviceId, api: CredentialAPI, tokens: IssuedTokens, signIn: SignInMethod) {
        self.homeserver = homeserver
        self.userId = userId
        self.deviceId = deviceId
        self.api = api
        self.tokens = tokens
        self.signIn = signIn
    }

    /// What the creation transaction stores in `credentials`.
    package var credentials: NewCredentials {
        NewCredentials(api: api, tokens: tokens)
    }
}

/// Why a legacy sign-in (password, login token, SSO) or a registration did not produce a session (EI 1.9).
/// Transport failures are reported as they are and never touch an existing account.
package enum SignInFailure: Error, Sendable, Equatable {
    /// `M_FORBIDDEN`: wrong user or password, or a login token the server refused.
    case wrongCredentials
    /// `M_USER_DEACTIVATED`.
    case userDeactivated
    /// `M_USER_LOCKED` or `M_USER_SUSPENDED`.
    case accountRestricted(AccountRestriction)
    /// The server does not offer this method (no `m.login.sso`, no registration).
    case methodNotOffered
    /// The browser sheet failed.
    case browser(WebAuthFailure)
    /// The user closed the browser sheet.
    case cancelled
    /// The SSO callback carried no `loginToken`.
    case callbackInvalid
    /// `M_WEAK_PASSWORD`: the server's own policy refused the new password of a registration, although it met
    /// `PasswordStrength`; the form asks for another.
    case weakPassword
    /// The registration's UIA exchange was abandoned.
    case interactiveAuthentication(UIAAbandonment)
    /// The request failed with this classified failure.
    case network(NetworkFailure)
    /// The login token's exchange left and no readable answer came back: the server may have signed in with it, so it is
    /// never sent again, and whether the sign-in finished is unknown.
    case finishUncertain

    /// The failure a login or registration request's `failure` stands for.
    init(_ failure: NetworkFailure) {
        switch failure {
        case .rejected(.forbidden, _): self = .wrongCredentials
        case .rejected(.userDeactivated, _): self = .userDeactivated
        case .rejected(.weakPassword, _): self = .weakPassword
        case .authentication(.accountRestricted(let restriction, _)): self = .accountRestricted(restriction)
        case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired,
            .rejected, .protocolViolation, .cancelled, .localFault:
            self = .network(failure)
        }
    }
}

/// Why an OAuth 2.0 sign-in did not produce a session, per stage (EI 1.9, auth report A6).
package enum OAuthFailure: Error, Sendable, Equatable {
    /// The server's metadata declares no dynamic client registration endpoint.
    case registrationNotOffered
    /// Dynamic client registration failed.
    case registration(NetworkFailure)
    /// The authorisation request could not be built (sign-up not offered, unbuildable URL).
    case attempt(AuthorizationAttemptError)
    /// The browser sheet failed.
    case browser(WebAuthFailure)
    /// The user cancelled.
    case cancelled
    /// The server or the user denied the authorisation.
    case denied(OAuthErrorCode)
    /// The callback was not one Fabric understands.
    case malformedCallback
    /// Only callbacks of other attempts (another `state`) kept arriving: the answers were not meant for this sign-in.
    case callbackOfAnotherAttempt
    /// The code or device-code exchange at the token endpoint failed.
    case exchange(NetworkFailure)
    /// `GET /account/whoami` with the new token failed.
    case identity(NetworkFailure)
    /// The server granted a device other than the one in the requested scope.
    case deviceMismatch(requested: DeviceId, granted: DeviceId?)
    /// The server's metadata declares no device authorisation endpoint.
    case deviceGrantNotOffered
    /// The device authorisation request failed.
    case deviceAuthorization(NetworkFailure)
    /// The device code expired before the user approved it.
    case deviceGrantExpired
    /// The device ID Fabric generated for the new device failed `DeviceId` validation: a local fault, never
    /// the server's, reported apart from the authorisation request so diagnostics point at the generator.
    case unbuildableDeviceId(IdentifierError)
    /// The code or device-code exchange left and no readable answer came back: the server may have issued the tokens, so
    /// the code is never sent again, and whether the sign-in finished is unknown.
    case finishUncertain
}
