package import FabricAPI
package import FabricCore
internal import Synchronization

/// The requests of a guest's upgrade (EI 1.36 steps 1, 2 and 4): the `whoami` checks, the server's OAuth preference, the
/// upgrade's `POST /register` through the UIA engine, and the continuity check of the upgraded device. The journal and
/// the commits are the runtime's `GuestUpgrade`; nothing here writes.
extension SignInFlows {
    /// `GET /account/whoami` with `token` (provisional, so a token the store no longer serves can be asked about).
    package func tokenOwner(_ token: AccessToken, on homeserver: HomeserverURL) async -> TokenOwnerAnswer {
        do throws(NetworkFailure) {
            let owner = try await sender.read(
                GetTokenOwner(), scope: .provisional(ProvisionalCredential(homeserver: homeserver, token: token)), options: readOptions()
            ).value
            return .owner(user: owner.userId, device: owner.deviceId, guest: owner.isGuest == true ? .guest : .full)
        } catch {
            switch error {
            case .authentication(.tokenRejected), .rejected(.unknownToken, _), .rejected(_, status: 401):
                return .rejected(error)
            case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired,
                .rejected, .protocolViolation, .cancelled, .localFault:
                return .failed(error)
            }
        }
    }

    /// Whether the server's legacy flows let an OAuth-aware client use `/register` (S14): `refused` when its
    /// `m.login.sso` flow sets `oauth_aware_preferred`; `unread` when `GET /login` could not be read, which says nothing
    /// about the server and is never told as a server that does not upgrade guests.
    package func legacyRegistration(on homeserver: HomeserverURL) async -> LegacyRegistrationAnswer {
        do throws(NetworkFailure) {
            let flows = try await sender.read(GetLoginFlows(), scope: .anonymous(homeserver), options: readOptions()).value
            return flows.prefersOAuth ? .refused : .allowed
        } catch {
            return .unread(error)
        }
    }

    /// The upgrade's registration: `POST /register` with `guest_access_token`, the guest's localpart as `username`, the
    /// password and the guest's device, answering the UIA stages through `responder` (EI 1.36 step 2). Like its email
    /// stage, its phone stage requests no token of its own: it completes in the stage's fallback page.
    package func upgradeGuest(
        token: AccessToken, user: UserId, device: DeviceId, password: Passphrase, on homeserver: HomeserverURL,
        responder: any UIAResponder
    ) async -> GuestRegisterAnswer {
        let sender = sender
        let options = options()
        let driver = UIADriver(authenticator: authenticator, responder: responder, emailTokens: UpgradeEmailTokens(), phone: .fallbackPage)
        let stages = StageCounter()
        let username = GuestLocalpart.of(user)
        let received: Received<RegisterResponse>
        do throws(UIAFailure) {
            received = try await driver.run(context: UIAContext(homeserver: homeserver, user: .user(username))) { auth throws(NetworkFailure) in
                stages.sent(auth)
                return try await sender.send(
                    Register(
                        request: RegisterRequest.guestUpgrade(
                            guestAccessToken: token, username: username, password: password, deviceId: device, auth: auth)),
                    scope: .anonymous(homeserver), options: options)
            }
        } catch {
            switch error {
            case .abandoned(.failed(let failure)):
                if !stages.anyStage, Self.refusesUpgrades(failure) {
                    return .notOffered
                }
                switch failure {
                case .outcomeUnknown:
                    return .outcomeUnknown(failure)
                case .serverUnavailable(let status) where Self.gatewayStatuses.contains(status):
                    // A gateway's 502, 503 or 504 can come after the server behind it finished the upgrade.
                    return .outcomeUnknown(failure)
                case .connectivity, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected, .protocolViolation,
                    .cancelled, .localFault:
                    return .failed(.network(failure))
                }
            case .abandoned(let reason):
                return .failed(.interactiveAuthentication(reason))
            }
        }
        let response = received.value
        guard let access = response.accessToken, let answered = response.deviceId else {
            return .failed(.network(.localFault(.unclassifiedTransportOutcome)))
        }
        let tokens = IssuedTokens(
            access: access, refresh: RefreshTokenGrant(response.refreshToken), lifetime: TokenLifetime(milliseconds: response.expiresInMs),
            issuedAt: issueInstant(of: received))
        return .answered(SignedInSession(homeserver: homeserver, userId: response.userId, deviceId: answered, api: .legacy, tokens: tokens, signIn: .password))
    }

    /// The statuses a proxy or gateway in front of the server answers when the server's own answer did not reach it
    /// (502 Bad Gateway, 503 Service Unavailable, 504 Gateway Timeout): the server may have upgraded meanwhile, so the
    /// upgrade's outcome is unknown and its journal row stays for the recovery's `whoami` to decide.
    private static let gatewayStatuses: Set<Int> = [502, 503, 504]

    /// Whether `failure` is a server's refusal to upgrade guests before any stage (EI 1.36 step 2, T7).
    private static func refusesUpgrades(_ failure: NetworkFailure) -> Bool {
        switch failure {
        case .rejected(.userInUse, _), .rejected(.guestAccessForbidden, _), .rejected(.forbidden, _): true
        case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected,
            .protocolViolation, .cancelled, .localFault:
            false
        }
    }

    /// The continuity check of an upgraded device (EI 1.11, 1.36 step 4): the own `/keys/query`, read with the upgraded
    /// token, lists `device` with exactly `keys`. Tried a few times on a failure that can pass (nobody may be watching: the
    /// recovery at launch runs it too); `.unchecked` ends nothing, since the device is the guest's own (audit
    /// once-and-order-5, G-1).
    package func upgradedDeviceContinues(_ session: SignedInSession, device: DeviceId, keys: DeviceIdentityKeys) async -> UpgradeContinuity {
        do throws(ReauthFailure) {
            switch try await continuity(of: session, expecting: device, keys: keys, patience: .bounded) {
            case .intact: return .intact
            case .broken: return .broken
            }
        } catch {
            return .unchecked
        }
    }

    /// The same-device password sign-in of an interrupted upgrade ("Finish creating your account", EI 1.36 recovery):
    /// `POST /login` naming the guest's device.
    package func finishUpgradeSignIn(user: UserId, device: DeviceId, password: Passphrase, on homeserver: HomeserverURL) async throws(SignInFailure)
        -> SignedInSession
    {
        try await login(
            LoginRequest(type: .password, identifier: .user(user.rawValue), password: password, deviceId: device, refreshToken: false),
            on: homeserver)
    }

    /// Logs out a token the upgrade obtained but does not keep (a failed continuity check, EI 1.11).
    package func discardUpgradeSession(_ session: SignedInSession) async {
        await logOut(session)
    }
}

/// What `whoami` answered for a token.
package enum TokenOwnerAnswer: Sendable, Equatable {
    /// The token's user and device, and whether the server reports a guest (`is_guest: true`; a missing field is a full
    /// account, `whoami.yaml`).
    case owner(user: UserId, device: DeviceId?, guest: GuestReport)
    /// The server rejected the token (401).
    case rejected(NetworkFailure)
    /// The read failed otherwise.
    case failed(NetworkFailure)
}

/// Whether the server lets a guest upgrade through the legacy `/register` (S14).
package enum LegacyRegistrationAnswer: Sendable, Equatable {
    /// `GET /login` was read and does not prefer OAuth.
    case allowed
    /// `GET /login` prefers OAuth (`oauth_aware_preferred`): the server does not upgrade guests this way.
    case refused
    /// `GET /login` could not be read: nothing is known, and the person may try again.
    case unread(NetworkFailure)
}

/// What `whoami` reports of a token's user.
package enum GuestReport: Sendable, Equatable {
    /// `is_guest: true`.
    case guest
    /// `is_guest: false`, or no field.
    case full
}

/// How the upgrade's registration ended.
package enum GuestRegisterAnswer: Sendable, Equatable {
    /// The server answered with a session.
    case answered(SignedInSession)
    /// The server does not upgrade guests: `M_USER_IN_USE`, `M_GUEST_ACCESS_FORBIDDEN` or `M_FORBIDDEN` before any stage.
    case notOffered
    /// The exchange was abandoned or failed before a request that could complete it.
    case failed(SignInFailure)
    /// A request whose outcome is unknown: the server may have upgraded.
    case outcomeUnknown(NetworkFailure)
}

/// The upgraded device's continuity.
package enum UpgradeContinuity: Sendable, Equatable {
    /// Listed with identical keys.
    case intact
    /// Missing or with other keys.
    case broken
    /// The check could not be made.
    case unchecked
}

/// Counts the UIA stages an exchange answered, so a refusal of the first, stage-less request is told apart.
private final class StageCounter: Sendable {
    /// Whether any request carried `auth`.
    private let answered = Mutex(false)

    /// Records one request.
    func sent(_ auth: UIAAuthData?) {
        if auth != nil {
            answered.withLock { $0 = true }
        }
    }

    /// Whether a stage was answered.
    var anyStage: Bool {
        answered.withLock { $0 }
    }
}

/// The upgrade answers no email stage.
private struct UpgradeEmailTokens: UIAEmailTokens {
    /// Refuses.
    func requestToken(address: String, clientSecret: String) async throws(NetworkFailure) -> ThreePidValidation {
        throw .rejected(.threepidMediumNotSupported, status: 400)
    }
}

/// The localpart of a user ID, the `username` an upgrade must send (S12).
enum GuestLocalpart {
    /// The text between `@` and the first `:`.
    static func of(_ user: UserId) -> String {
        let text = user.rawValue.dropFirst()
        return String(text.prefix { $0 != ":" })
    }
}
