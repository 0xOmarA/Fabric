package import FabricAPI
package import FabricCore
package import Foundation
internal import os

/// The legacy `/login` API (EI 1.9, ES 1.4.3): password, login token and SSO.
extension SignInFlows {
    /// Signs in with a password. The request asks for a refresh token (owner decision 11, CR-W4-14), so a server
    /// that expires access tokens issues a renewable pair the owner's refresher renews silently. It names the device an
    /// earlier attempt on the server kept (`SignInDeviceMemory`: a sign-in whose end was unknown may have left a session
    /// for it, which this one replaces), and otherwise none, so the server allocates a fresh device (C9). A server that
    /// issues no refresh token gives a session that ends with `soft_logout` and the same-device re-login.
    package func signIn(
        user: UserIdentifier, password: Passphrase, on homeserver: HomeserverURL, deviceName: String? = nil
    ) async throws(SignInFailure) -> SignedInSession {
        try await login(
            LoginRequest(
                type: .password, identifier: user, password: password, deviceId: devices.device(on: homeserver),
                initialDeviceDisplayName: deviceName, refreshToken: true),
            on: homeserver)
    }

    /// Signs in with a login token (`m.login.token`): the token of an SSO callback, or one generated on another
    /// signed-in device (`POST /login/get_token`). Like the password sign-in it asks for a refresh token. The exchange
    /// is a finishing request: a failure that can pass sends it again while the token lives (`login`).
    package func signIn(
        loginToken: String, on homeserver: HomeserverURL, deviceName: String? = nil
    ) async throws(SignInFailure) -> SignedInSession {
        try await login(
            LoginRequest(
                type: .token, token: loginToken, deviceId: try? attemptDevice(on: homeserver), initialDeviceDisplayName: deviceName,
                refreshToken: true),
            on: homeserver)
    }

    /// Signs in through the homeserver's single sign-on: opens `/login/sso/redirect[/{idpId}]` in the browser
    /// sheet with the bundle-identifier callback naming a fresh attempt identifier, then exchanges the `loginToken`
    /// of the one callback that names it; `observer` hears `.finishing` when the browser handed back and how the
    /// exchange goes.
    package func signInWithSSO(
        on homeserver: HomeserverURL, provider: SSOProvider, intent: AuthorizationIntent = .signIn,
        deviceName: String? = nil, observer: any SignInFinishObserver = SilentFinish()
    ) async throws(SignInFailure) -> SignedInSession {
        let device = try? attemptDevice(on: homeserver)
        let token = try await ssoLoginToken(on: homeserver, provider: provider, intent: intent)
        await observer.finishing(.finishing)
        return try await login(
            LoginRequest(type: .token, token: token, deviceId: device, initialDeviceDisplayName: deviceName, refreshToken: true),
            on: homeserver, observer: observer)
    }

    /// Opens the SSO redirect of a new attempt and returns the `loginToken` of its callback (sign-in, sign-up and
    /// SSO re-authentication alike). The attempt's identifier is drawn here and forgotten when this returns, so it
    /// is single use: a callback that does not carry it (sso_login.md, security considerations 1 and 2) is never
    /// exchanged.
    func ssoLoginToken(
        on homeserver: HomeserverURL, provider: SSOProvider, intent: AuthorizationIntent
    ) async throws(SignInFailure) -> String {
        let attempt = SSOAttemptIdentifier.random()
        let url: URL
        do throws(RequestBuildError) {
            url = try SSORedirectLocator.url(on: homeserver, provider: provider, intent: intent, channel: channel, attempt: attempt)
        } catch {
            throw .callbackInvalid
        }
        return try await ssoLoginToken(opening: url, for: attempt, presentationsLeft: Self.maximumPresentations)
    }

    /// Opens `url` until a callback of `attempt` arrives. A callback that is not this attempt's (another path, no or
    /// another identifier, no or an empty token: an unsolicited or replayed login) is ignored and the sheet opens
    /// again, at most `presentationsLeft` times, the way the code grant treats a `state` mismatch.
    private func ssoLoginToken(
        opening url: URL, for attempt: SSOAttemptIdentifier, presentationsLeft: Int
    ) async throws(SignInFailure) -> String {
        guard presentationsLeft > 0 else {
            throw .callbackInvalid
        }
        let result: WebAuthResult
        do throws(WebAuthFailure) {
            result = try await authenticator.authenticate(
                WebAuthRequest(
                    url: url,
                    completion: .callback(scheme: channel.bundleIdentifier, claim: CallbackClaim(name: SSOCallbackQuery.attempt, value: attempt.text))))
        } catch {
            switch error {
            case .cancelledByUser: throw .cancelled
            case .alreadyInProgress, .presentationUnavailable, .systemFailure: throw .browser(error)
            }
        }
        switch result {
        case .dismissed:
            throw .cancelled
        case .callback(let callback):
            guard let token = SSOCallback.loginToken(in: callback, for: attempt, channel: channel) else {
                Log.identity.notice("ignored a single sign-on callback that is not the waiting attempt's")
                return try await ssoLoginToken(opening: url, for: attempt, presentationsLeft: presentationsLeft - 1)
            }
            return token
        }
    }

    /// Sends `request` to `POST /login` and builds the session from the answer.
    ///
    /// A login token came from a browser round trip (SSO) or another device, lives a short while and is spent by the
    /// server's first answer, so its exchange is a single-use finishing request (`finishing`): it goes again only when it
    /// certainly never reached the server, and a request that left without a readable answer ends as
    /// `finishUncertain`, never sent again with the same token (the next attempt names the same device and takes the
    /// place of a session the server made). A refusal is final. A password is sent once: refused by the limit, the
    /// person sees the wait and decides. A sign-in that finished forgets the device kept for the server.
    func login(
        _ request: LoginRequest, on homeserver: HomeserverURL, observer: any SignInFinishObserver = SilentFinish()
    ) async throws(SignInFailure) -> SignedInSession {
        let received: Received<LoginResponse>
        do throws(NetworkFailure) {
            if request.type == .token {
                received = try await finishing(until: finishingDeadline(), use: .singleUse, observer: observer) { () async throws(NetworkFailure) in
                    try await sender.send(Login(request: request), scope: .anonymous(homeserver), options: options())
                }
            } else {
                received = try await sender.send(Login(request: request), scope: .anonymous(homeserver), options: options())
            }
        } catch {
            if request.type == .token, Self.mayHaveSpent(error) {
                Log.identity.notice("a login token's exchange left without a readable answer (\(cases: error.failureClass)); its end is unknown")
                throw .finishUncertain
            }
            throw SignInFailure(error)
        }
        finished(with: request.deviceId, on: homeserver)
        let response = received.value
        return SignedInSession(
            homeserver: homeserver, userId: response.userId, deviceId: response.deviceId, api: .legacy,
            tokens: IssuedTokens(login: response, issuedAt: issueInstant(of: received)), signIn: request.type == .password ? .password : .withoutPassword)
    }
}

/// Reads the legacy SSO callback `<bundle id>:/sso/callback?attempt=<id>&loginToken=…` (sso_login.md, security
/// considerations 1 and 2): every request to the `redirectUrl` is validated, since anything on the Mac can open a
/// URL of Fabric's scheme.
package enum SSOCallback {
    /// The `loginToken` of `callback` when it is a callback of `attempt`: exactly the channel's SSO callback path,
    /// exactly one `attempt` item equal to the attempt's identifier and exactly one non-empty `loginToken`; `nil`
    /// for anything else, which the caller ignores.
    package static func loginToken(in callback: URL, for attempt: SSOAttemptIdentifier, channel: Channel) -> String? {
        guard callback.absoluteString.prefix(while: { $0 != "?" && $0 != "#" }) == OAuthRedirect.ssoCallback(channel: channel),
            let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems
        else {
            return nil
        }
        let attempts = items.filter { $0.name == SSOCallbackQuery.attempt }
        let tokens = items.filter { $0.name == SSOCallbackQuery.loginToken }
        guard attempts.count == 1, attempts.first?.value == attempt.text, tokens.count == 1,
            let token = tokens.first?.value, !token.isEmpty
        else {
            return nil
        }
        return token
    }
}
