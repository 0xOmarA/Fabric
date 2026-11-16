package import FabricAPI
internal import FabricCore

/// OAuth 2.0 sign-in with the device authorisation grant, "Sign in with another device" (EI 1.9, ES 1.4.3,
/// RFC 8628): used when no browser session can be presented.
extension SignInFlows {
    /// Registers a new client (each device grant is its own authorisation flow), requests a device code for a
    /// fresh device, shows the user code and verification address through `presenter`, and polls the token
    /// endpoint every `interval` seconds (5 when the server names none) on the continuous clock, 5 s slower after
    /// each `slow_down`, until the user approves, denies, or the code expires.
    package func signInWithDeviceGrant(
        metadata: AuthServerMetadata, on homeserver: HomeserverURL, presenter: any DeviceGrantPresenter
    ) async throws(OAuthFailure) -> SignedInSession {
        guard let endpoint = metadata.deviceAuthorizationEndpoint else {
            throw .deviceGrantNotOffered
        }
        let clientId = try await registerClient(at: metadata, on: homeserver)
        let device = try Self.freshDeviceId()
        let authorization: DeviceAuthorizationResponse
        do throws(NetworkFailure) {
            authorization = try await sender.send(
                OAuthDeviceAuthorization(
                    endpoint: endpoint,
                    request: DeviceAuthorizationRequest(clientId: clientId, scope: OAuthScope.matrix(deviceId: device, names: scopeNames(on: homeserver)))),
                scope: .anonymous(homeserver), options: options()
            ).value
        } catch {
            throw .deviceAuthorization(error)
        }
        await presenter.show(DeviceGrantPrompt(authorization))
        let start = clock.now
        let received = try await poll(
            OAuthToken(
                endpoint: metadata.tokenEndpoint,
                request: OAuthTokenRequest(clientId: clientId, grant: .deviceCode(authorization.deviceCode))),
            on: homeserver, interval: .seconds(authorization.interval.flatMap { $0 > 0 ? $0 : nil } ?? Self.defaultInterval),
            until: start.advanced(by: .seconds(authorization.expiresIn)))
        let tokens = IssuedTokens(oauth: received.value, issuedAt: issueInstant(of: received))
        return try await confirmed(
            tokens, device: device, api: .oauth(OAuthSession(metadata: metadata, clientId: clientId)), on: homeserver)
    }

    /// Waits `interval`, then asks the token endpoint once; pending answers poll again.
    private func poll(
        _ request: OAuthToken, on homeserver: HomeserverURL, interval: Duration, until deadline: ClockReading
    ) async throws(OAuthFailure) -> Received<OAuthTokenResponse> {
        let wake = clock.now.advanced(by: interval)
        guard wake < deadline else {
            throw .deviceGrantExpired
        }
        do throws(CancellationError) {
            try await clock.sleep(until: wake)
        } catch {
            throw .cancelled
        }
        do throws(NetworkFailure) {
            return try await sender.send(request, scope: .anonymous(homeserver), options: options())
        } catch {
            switch error {
            case .rejected(.oauth(.authorizationPending), _):
                return try await poll(request, on: homeserver, interval: interval, until: deadline)
            case .rejected(.oauth(.slowDown), _):
                return try await poll(request, on: homeserver, interval: interval + Self.slowDownStep, until: deadline)
            case .rejected(.oauth(.expiredToken), _):
                throw .deviceGrantExpired
            case .rejected(.oauth(.accessDenied), _):
                throw .denied(.accessDenied)
            case .cancelled:
                throw .cancelled
            case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired,
                .rejected, .protocolViolation, .localFault:
                throw .exchange(error)
            }
        }
    }

    /// The polling interval when the server names none, in seconds (RFC 8628).
    private static let defaultInterval: Int64 = 5

    /// How much slower each `slow_down` makes the polling (RFC 8628).
    private static let slowDownStep: Duration = .seconds(5)
}

/// What the user needs to approve a device grant on another device: shown as text and as a QR image of
/// `verificationURIComplete` (CoreImage, in FabricUI).
package struct DeviceGrantPrompt: Sendable, Equatable {
    /// The code the user types.
    package let userCode: String
    /// The address where the user types it.
    package let verificationURI: String
    /// The address with the code embedded, when the server offers one.
    package let verificationURIComplete: String?
    /// How long the code stays valid.
    package let validFor: Duration

    /// The prompt of a device authorisation answer.
    init(_ response: DeviceAuthorizationResponse) {
        userCode = response.userCode
        verificationURI = response.verificationURI
        verificationURIComplete = response.verificationURIComplete
        validFor = .seconds(response.expiresIn)
    }
}

/// Shows a device grant's prompt to the user (the sign-in sheet in the app, a script in tests).
package protocol DeviceGrantPresenter: Sendable {
    /// Shows `prompt`; returns once it is on screen, while polling continues.
    func show(_ prompt: DeviceGrantPrompt) async
}
