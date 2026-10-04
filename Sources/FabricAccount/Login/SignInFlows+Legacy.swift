package import FabricAPI
package import FabricCore
internal import Foundation

/// The legacy `/login` API (EI 1.9, ES 1.4.3): password, login token and SSO.
extension SignInFlows {
    /// Signs in with a password. The request asks for no refresh token and names no device, so the server
    /// allocates a fresh device (C9) and the token cannot be revoked by a lost refresh response (attack
    /// R1-P12); a server that still expires it answers `soft_logout` and the same-device re-login follows.
    package func signIn(
        user: UserIdentifier, password: Passphrase, on homeserver: HomeserverURL, deviceName: String? = nil
    ) async throws(SignInFailure) -> SignedInSession {
        try await login(
            LoginRequest(
                type: .password, identifier: user, password: password, initialDeviceDisplayName: deviceName,
                refreshToken: false),
            on: homeserver)
    }

    /// Signs in with a login token (`m.login.token`): the token of an SSO callback, or one generated on another
    /// signed-in device (`POST /login/get_token`).
    package func signIn(
        loginToken: String, on homeserver: HomeserverURL, deviceName: String? = nil
    ) async throws(SignInFailure) -> SignedInSession {
        try await login(
            LoginRequest(type: .token, token: loginToken, initialDeviceDisplayName: deviceName, refreshToken: false),
            on: homeserver)
    }

    /// Signs in through the homeserver's single sign-on: opens `/login/sso/redirect[/{idpId}]` in the browser
    /// sheet with the bundle-identifier callback, then exchanges the callback's `loginToken` once.
    package func signInWithSSO(
        on homeserver: HomeserverURL, provider: SSOProvider, intent: AuthorizationIntent = .signIn,
        deviceName: String? = nil
    ) async throws(SignInFailure) -> SignedInSession {
        let token = try await ssoLoginToken(on: homeserver, provider: provider, intent: intent)
        return try await signIn(loginToken: token, on: homeserver, deviceName: deviceName)
    }

    /// Opens the SSO redirect and returns the `loginToken` its callback carries.
    func ssoLoginToken(
        on homeserver: HomeserverURL, provider: SSOProvider, intent: AuthorizationIntent
    ) async throws(SignInFailure) -> String {
        let url: URL
        do throws(RequestBuildError) {
            url = try SSORedirectLocator.url(on: homeserver, provider: provider, intent: intent, channel: channel)
        } catch {
            throw .callbackInvalid
        }
        let result: WebAuthResult
        do throws(WebAuthFailure) {
            result = try await authenticator.authenticate(
                WebAuthRequest(url: url, completion: .callback(scheme: channel.bundleIdentifier)))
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
            guard let token = SSOCallback.loginToken(in: callback, expecting: OAuthRedirect.ssoCallback(channel: channel)) else {
                throw .callbackInvalid
            }
            return token
        }
    }

    /// Sends `request` to `POST /login` and builds the session from the answer.
    func login(_ request: LoginRequest, on homeserver: HomeserverURL) async throws(SignInFailure) -> SignedInSession {
        let received: Received<LoginResponse>
        do throws(NetworkFailure) {
            received = try await sender.send(Login(request: request), scope: .anonymous(homeserver), options: options())
        } catch {
            throw SignInFailure(error)
        }
        let response = received.value
        return SignedInSession(
            homeserver: homeserver, userId: response.userId, deviceId: response.deviceId, api: .legacy,
            tokens: IssuedTokens(login: response, issuedAt: issueInstant(of: received)))
    }
}

/// Reads the legacy SSO callback `<bundle id>:/sso/callback?loginToken=…`.
enum SSOCallback {
    /// The `loginToken` of `callback`, or `nil` when the callback is not for `redirect` or carries none.
    static func loginToken(in callback: URL, expecting redirect: String) -> String? {
        guard callback.absoluteString.prefix(while: { $0 != "?" && $0 != "#" }) == redirect,
            let components = URLComponents(url: callback, resolvingAgainstBaseURL: false)
        else {
            return nil
        }
        return components.queryItems?.first { $0.name == "loginToken" }?.value.flatMap { $0.isEmpty ? nil : $0 }
    }
}
