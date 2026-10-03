package import FabricCore
package import Foundation

/// Builds the address the system browser session opens for legacy single sign-on (ES 1.4.3): the
/// homeserver's `/login/sso/redirect[/{idpId}]` with Fabric's one callback scheme as `redirectUrl`. The
/// coordinator never sends these operations; they are browser navigation.
package enum SSORedirectLocator {
    /// The URL of the redirect endpoint for `provider` on `homeserver`; the browser session ends when the
    /// server redirects to the channel's `<bundle id>:/sso/callback`, whose `loginToken` then goes to
    /// `POST /login` as `m.login.token`.
    package static func url(
        on homeserver: HomeserverURL, provider: SSOProvider, intent: AuthorizationIntent, channel: Channel
    ) throws(RequestBuildError) -> URL {
        let redirect = OAuthRedirect.ssoCallback(channel: channel)
        switch provider {
        case .homeserverChoice:
            return try RedirectToSSO(redirectUrl: redirect, action: homeserverAction(for: intent)).url(on: homeserver)
        case .identityProvider(let id):
            return try RedirectToIdP(idpId: id, redirectUrl: redirect, action: providerAction(for: intent)).url(on: homeserver)
        }
    }

    /// The `action` of a sign-in or sign-up, for `RedirectToSSO`.
    private static func homeserverAction(for intent: AuthorizationIntent) -> RedirectToSSOAction {
        switch intent {
        case .signIn: .login
        case .signUp: .register
        }
    }

    /// The `action` of a sign-in or sign-up, for `RedirectToIdP`.
    private static func providerAction(for intent: AuthorizationIntent) -> RedirectToIdPAction {
        switch intent {
        case .signIn: .login
        case .signUp: .register
        }
    }
}

/// Which provider the redirect names.
package enum SSOProvider: Sendable, Hashable {
    /// The homeserver offers one provider or lets the user choose on its own page.
    case homeserverChoice
    /// A provider the `m.login.sso` flow listed, by its opaque `id`.
    case identityProvider(String)
}
