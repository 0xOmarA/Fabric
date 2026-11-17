package import FabricAPI
internal import FabricCore
internal import os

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
        let device = try attemptDevice(on: homeserver)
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
        let session = try await confirmed(
            tokens, device: device, api: .oauth(OAuthSession(metadata: metadata, clientId: clientId)), on: homeserver)
        finished(with: device, on: homeserver)
        return session
    }

    /// Waits `interval`, then asks the token endpoint once; pending answers poll again.
    ///
    /// A poll that fails for a reason that can pass (no connection, a dropped or timed-out answer, a 5xx, an answer Fabric
    /// could not read, the server's limit, whose wait the coordinator's admission holds) polls again on the same interval,
    /// until the code's own lifetime ends (audit once-and-order-3, N-1): while the person has not approved, the server's
    /// answer is "pending", and throwing a poll away would discard an approval the person may give. A lost or unreadable
    /// answer may, though, have been the one that carried the tokens, which spends the device code
    /// (`afterLostAnswer`, lead's decision on sign-in-finish-is-single-use): a later poll the server answers with
    /// `invalid_grant` or `expired_token`, or the code's lifetime ending before any later answer, is then the uncertain
    /// end (`finishUncertain`, never "the code expired"), and the next attempt names the same device. A pending answer
    /// after the loss shows the code unspent. Only a final answer otherwise (the person or the server refused, the code
    /// expired, any other refusal) ends the grant.
    private func poll(
        _ request: OAuthToken, on homeserver: HomeserverURL, interval: Duration, until deadline: ClockReading, afterLostAnswer: Bool = false
    ) async throws(OAuthFailure) -> Received<OAuthTokenResponse> {
        let wake = clock.now.advanced(by: interval)
        guard wake < deadline else {
            throw afterLostAnswer ? .finishUncertain : .deviceGrantExpired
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
            case .rejected(.oauth(.expiredToken), _), .rejected(.oauth(.invalidGrant), _):
                if afterLostAnswer {
                    Log.identity.notice("a device grant's code was refused after a poll whose answer was lost; its end is unknown")
                    throw .finishUncertain
                }
                if case .rejected(.oauth(.expiredToken), _) = error {
                    throw .deviceGrantExpired
                }
                throw .exchange(error)
            case .rejected(.oauth(.accessDenied), _):
                throw .denied(.accessDenied)
            case .cancelled:
                throw .cancelled
            case .connectivity(.tls(.certificateDate)), .connectivity(.tls(.certificateUntrusted)), .connectivity(.tls(.certificateInvalid)),
                .connectivity(.tls(.clientCertificateRequired)):
                throw .exchange(error)
            case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .protocolViolation:
                let lost = afterLostAnswer || Self.mayHaveSpent(error)
                Log.identity.notice("a device grant poll failed (\(cases: error.failureClass)); the grant is still waiting and polls again")
                return try await poll(request, on: homeserver, interval: interval, until: deadline, afterLostAnswer: lost)
            case .authentication, .interactiveAuthRequired, .rejected, .localFault:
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
