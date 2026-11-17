package import FabricAPI
internal import FabricCore
internal import Foundation
internal import os

/// OAuth 2.0 sign-in with the authorisation-code grant (EI 1.9, ES 1.4.3; auth report A6).
extension SignInFlows {
    /// Signs in (or, with `.signUp`, registers with `prompt=create`) at the authorisation server `metadata`
    /// describes, for a fresh device whose ID Fabric chooses (10 letters, in the scope).
    ///
    /// Dynamic client registration at the start of the flow (every flow registers anew), an
    /// `AuthorizationAttempt` with PKCE S256, single-use `state` and `response_mode=query`, the browser sheet with
    /// the bundle-identifier callback, one code exchange (the attempt is consumed by it, so a duplicate callback
    /// can never exchange twice), then `GET /account/whoami` with the new token to confirm the user and the
    /// device. No `openid` scope and no local-clock validation of anything. The exchange and `whoami` are finishing
    /// requests (`finishing`), tried again on a failure that can pass while the code lives; `observer` hears how they go.
    package func signInWithOAuth(
        metadata: AuthServerMetadata, on homeserver: HomeserverURL, intent: AuthorizationIntent = .signIn,
        observer: any SignInFinishObserver = SilentFinish()
    ) async throws(OAuthFailure) -> SignedInSession {
        try await authorize(metadata: metadata, on: homeserver, intent: intent, device: try attemptDevice(on: homeserver), observer: observer)
    }

    /// Runs the authorisation-code grant for `device`: the server's attempt device (`attemptDevice`), or the
    /// soft-logged-out account's own device on re-authentication (EI 1.11). Each call is one authorisation flow and
    /// registers its own client; re-presenting the same attempt after a stale callback stays inside the flow and does not
    /// register again. The code exchange spends the code: it is never sent twice, and an exchange that left without a
    /// readable answer ends as `finishUncertain`.
    func authorize(
        metadata: AuthServerMetadata, on homeserver: HomeserverURL, intent: AuthorizationIntent, device: DeviceId,
        checked: CheckedDevice = .new, observer: any SignInFinishObserver = SilentFinish()
    ) async throws(OAuthFailure) -> SignedInSession {
        let clientId = try await registerClient(at: metadata, on: homeserver)
        let attempt: AuthorizationAttempt
        do throws(AuthorizationAttemptError) {
            attempt = try AuthorizationAttempt.begin(
                metadata: metadata, clientId: clientId, redirectURI: OAuthRedirect.oauthCallback(channel: channel),
                deviceId: device, intent: intent, scopeNames: scopeNames(on: homeserver))
        } catch {
            throw .attempt(error)
        }
        let code = try await code(for: attempt, presentationsLeft: Self.maximumPresentations)
        await observer.finishing(.finishing)
        let deadline = finishingDeadline()
        let request = attempt.tokenRequest(exchanging: code)
        let received: Received<OAuthTokenResponse>
        do throws(NetworkFailure) {
            received = try await finishing(until: deadline, use: .singleUse, observer: observer) { () async throws(NetworkFailure) in
                try await sender.send(
                    OAuthToken(endpoint: metadata.tokenEndpoint, request: request), scope: .anonymous(homeserver),
                    options: options())
            }
        } catch {
            if error == .cancelled {
                throw .cancelled
            }
            if Self.mayHaveSpent(error) {
                Log.identity.notice("an authorisation code's exchange left without a readable answer (\(cases: error.failureClass)); its end is unknown")
                throw .finishUncertain
            }
            throw .exchange(error)
        }
        let tokens = IssuedTokens(oauth: received.value, issuedAt: issueInstant(of: received))
        let session = try await confirmed(
            tokens, device: device, api: .oauth(OAuthSession(metadata: metadata, clientId: clientId)), on: homeserver,
            until: deadline, checked: checked, observer: observer)
        finished(with: device, on: homeserver)
        return session
    }

    /// A new client registration at the authorisation server of `metadata`, made at the start of every
    /// authorisation flow (code grant or device grant) as the spec requires (client-server API, "Client
    /// registration": the server may delete a registration with no active session, so an earlier `client_id` can
    /// be stale). The returned `client_id` serves the whole flow and is kept in the session's `OAuthSession` for
    /// refresh and revocation; nothing caches it across flows.
    func registerClient(at metadata: AuthServerMetadata, on homeserver: HomeserverURL) async throws(OAuthFailure) -> String {
        guard let endpoint = metadata.registrationEndpoint else {
            throw .registrationNotOffered
        }
        do throws(NetworkFailure) {
            return try await sender.send(
                OAuthRegister(endpoint: endpoint, metadata: .fabric(channel: channel)), scope: .anonymous(homeserver),
                options: options()
            ).value.clientId
        } catch {
            throw .registration(error)
        }
    }

    /// `GET /account/whoami` with the new access token: the session's user, and a check that the server granted
    /// the device the scope asked for. It is a finishing request: a failure that can pass sends it again, for a new
    /// device until `deadline`, for the account's own device as `checked` says.
    ///
    /// A server that granted another device proves the session is not the one asked for, and its tokens are revoked.
    /// Otherwise what happens to tokens nobody could confirm depends on whose device they are (`CheckedDevice`): a new
    /// device's are revoked (whoami failed for good, or the person cancelled), so no unused device and token pair stays
    /// live on the server, and a cancelled sign-in revokes them in a task of its own, which the cancellation does not
    /// stop; the account's own device's are never ended for that, since ending them would delete this Mac's device and
    /// its keys at the server (audit once-and-order-4, A-4): they are dropped unused.
    func confirmed(
        _ tokens: IssuedTokens, device: DeviceId, api: CredentialAPI, on homeserver: HomeserverURL, until deadline: ClockReading? = nil,
        checked: CheckedDevice = .new, observer: any SignInFinishObserver = SilentFinish()
    ) async throws(OAuthFailure) -> SignedInSession {
        let owner: GetTokenOwnerResponse
        do throws(NetworkFailure) {
            let received = try await finishing(
                until: Self.deadline(for: checked, from: deadline ?? finishingDeadline()), tries: Self.tries(for: checked), observer: observer
            ) { () async throws(NetworkFailure) in
                try await sender.read(
                    GetTokenOwner(), scope: .provisional(ProvisionalCredential(homeserver: homeserver, token: tokens.access)),
                    options: readOptions())
            }
            estimate.observe(received.serverDate)
            owner = received.value
        } catch {
            switch checked {
            case .new:
                guard error != .cancelled else {
                    await activity.root("signIn.discardCancelled") { [self] in
                        await discard(tokens, issuedBy: api, on: homeserver)
                    }.value
                    throw .cancelled
                }
                await discard(tokens, issuedBy: api, on: homeserver)
            case .own:
                Log.identity.notice("the own device's new session could not be confirmed; its tokens are dropped unused and the device is kept")
                if error == .cancelled {
                    throw .cancelled
                }
            }
            throw .identity(error)
        }
        guard owner.deviceId == device else {
            await discard(tokens, issuedBy: api, on: homeserver)
            throw .deviceMismatch(requested: device, granted: owner.deviceId)
        }
        return SignedInSession(homeserver: homeserver, userId: owner.userId, deviceId: device, api: api, tokens: tokens, signIn: .withoutPassword)
    }

    /// The deadline a check of `checked` is tried until: `deadline` for a new device or a bounded check, none for a check
    /// tried until it is answered.
    static func deadline(for checked: CheckedDevice, from deadline: ClockReading) -> ClockReading? {
        checked == .own(.untilAnswered) ? nil : deadline
    }

    /// How many times a check of `checked` is sent: a few, or with no limit for a check tried until it is answered.
    static func tries(for checked: CheckedDevice) -> Int? {
        checked == .own(.untilAnswered) ? nil : finishingTries
    }

    /// Opens the attempt's URL until a callback for it arrives. A callback with another attempt's `state` (a
    /// stale or duplicated redirect) is ignored and the sheet opens again, at most `presentationsLeft` times.
    private func code(
        for attempt: borrowing AuthorizationAttempt, presentationsLeft: Int
    ) async throws(OAuthFailure) -> AuthorizationCode {
        guard presentationsLeft > 0 else {
            throw .callbackOfAnotherAttempt
        }
        let result: WebAuthResult
        do throws(WebAuthFailure) {
            result = try await authenticator.authenticate(
                WebAuthRequest(
                    url: attempt.url,
                    completion: .callback(scheme: channel.bundleIdentifier, claim: CallbackClaim(name: "state", value: attempt.state.text))))
        } catch {
            switch error {
            case .cancelledByUser: throw .cancelled
            case .alreadyInProgress, .presentationUnavailable, .systemFailure: throw .browser(error)
            }
        }
        guard case .callback(let callback) = result else {
            throw .cancelled
        }
        switch attempt.interpret(callback: callback) {
        case .code(let code):
            return code
        case .denied(let error):
            throw .denied(error)
        case .malformed:
            throw .malformedCallback
        case .stateMismatch:
            return try await code(for: attempt, presentationsLeft: presentationsLeft - 1)
        }
    }

    /// A device ID for a new OAuth device: 10 characters `A-Z` (ES 1.4.3).
    static func freshDeviceId() throws(OAuthFailure) -> DeviceId {
        var generator = SystemRandomNumberGenerator()
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let text = String((0..<10).compactMap { _ in letters.randomElement(using: &generator) })
        do throws(IdentifierError) {
            return try DeviceId(text)
        } catch {
            throw .unbuildableDeviceId(error)
        }
    }
}
