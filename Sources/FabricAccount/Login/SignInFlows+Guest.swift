package import FabricAPI
package import FabricCore

/// Guest sign-in (`guest_access.md`, ES 3.2 module table): a guest is an account the server creates without
/// credentials through `POST /register?kind=guest`, which may read world-readable rooms and join rooms whose
/// `m.room.guest_access` is `can_join`, through the subset of the API the module lists.
extension SignInFlows {
    /// Registers a guest on `homeserver` with a first device named `deviceName`.
    ///
    /// Discovery cannot tell whether a server registers guests (no capability or flow says so), so the sheet offers
    /// guest sign-in beside registration and a server that does not register guests answers with
    /// `M_GUEST_ACCESS_FORBIDDEN` (or `M_FORBIDDEN`), which ends as `SignInFailure.methodNotOffered`. Like every
    /// sign-in request it goes out under the anonymous scope and fails at once when offline.
    package func signInAsGuest(on homeserver: HomeserverURL, deviceName: String? = nil) async throws(SignInFailure) -> GuestSession {
        let received: Received<RegisterResponse>
        do throws(NetworkFailure) {
            received = try await sender.send(
                Register(kind: .guest, request: RegisterRequest(initialDeviceDisplayName: deviceName)), scope: .anonymous(homeserver), options: options())
        } catch {
            switch error {
            case .rejected(.guestAccessForbidden, _), .rejected(.forbidden, _): throw .methodNotOffered
            case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected,
                .protocolViolation, .cancelled, .localFault:
                throw SignInFailure(error)
            }
        }
        let response = received.value
        guard let access = response.accessToken, let device = response.deviceId else {
            throw .network(.localFault(.unclassifiedTransportOutcome))
        }
        let tokens = IssuedTokens(
            access: access, refresh: RefreshTokenGrant(response.refreshToken), lifetime: TokenLifetime(milliseconds: response.expiresInMs),
            issuedAt: issueInstant(of: received), arrival: .received(received.receivedAt))
        return GuestSession(homeserver: homeserver, userId: response.userId, deviceId: device, tokens: tokens)
    }
}

/// What a guest sign-in produced (`guest_access.md`): the guest user and device the server created and their tokens,
/// always issued by the legacy API.
///
/// It is its own type, not a `SignedInSession`, so it cannot be handed to `AccountCreation`: a guest may call only the
/// endpoints the module lists, and the account runtime has no guest mode that keeps its bootstrap (cross-signing, key
/// backup, secret storage), receipts, read markers, typing, presence and account-data edits within them, so a guest
/// stored as an ordinary account would fail that work on every launch.
package struct GuestSession: Sendable, Equatable {
    /// The homeserver base URL the guest belongs to.
    package let homeserver: HomeserverURL
    /// The guest user the server created.
    package let userId: UserId
    /// The guest's device.
    package let deviceId: DeviceId
    /// The tokens.
    package let tokens: IssuedTokens

    /// A guest session of the given parts.
    package init(homeserver: HomeserverURL, userId: UserId, deviceId: DeviceId, tokens: IssuedTokens) {
        self.homeserver = homeserver
        self.userId = userId
        self.deviceId = deviceId
        self.tokens = tokens
    }
}
