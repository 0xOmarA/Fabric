package import FabricCore
package import Foundation

/// Builds the address the system browser session opens for legacy single sign-on (ES 1.4.3): the
/// homeserver's `/login/sso/redirect[/{idpId}]` with Fabric's one callback scheme as `redirectUrl`, carrying the
/// attempt's single-use identifier (sso_login.md, security consideration 2) so a callback that does not name it
/// can be told apart and ignored. The coordinator never sends these operations; they are browser navigation.
package enum SSORedirectLocator {
    /// The URL of the redirect endpoint for `provider` on `homeserver`; the browser session ends when the
    /// server redirects to the channel's `<bundle id>:/sso/callback?attempt=<attempt>` with `loginToken` added,
    /// and only a callback naming `attempt` has its `loginToken` sent to `POST /login` as `m.login.token`.
    package static func url(
        on homeserver: HomeserverURL, provider: SSOProvider, intent: AuthorizationIntent, channel: Channel,
        attempt: SSOAttemptIdentifier
    ) throws(RequestBuildError) -> URL {
        let redirect = OAuthRedirect.ssoCallback(channel: channel, attempt: attempt)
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

/// The identifier of one legacy SSO attempt (sso_login.md, security consideration 2): 32 random characters of the
/// URL-safe alphabet (192 bits), carried as the `attempt` query item of the attempt's `redirectUrl`. A callback is
/// taken only when it names the identifier of the attempt waiting for it, so a URL another process or page opens
/// (an unsolicited login) or a callback replayed after its attempt ended is never exchanged. Each attempt draws a
/// fresh one and forgets it when it ends, which makes it single use.
package struct SSOAttemptIdentifier: Sendable, Hashable {
    /// The identifier text, as the `attempt` query item carries it.
    package let text: String

    /// A fresh identifier from the system generator.
    package static func random() -> SSOAttemptIdentifier {
        var generator = SystemRandomNumberGenerator()
        return random(using: &generator)
    }

    /// A fresh identifier drawn from `generator`, so tests can fix it.
    package static func random(using generator: inout some RandomNumberGenerator) -> SSOAttemptIdentifier {
        SSOAttemptIdentifier(text: URLSafeText.random(count: length, using: &generator))
    }

    /// An identifier of `text`; only `random` makes one, so every identifier is fresh random text.
    private init(text: String) {
        self.text = text
    }

    /// Characters per identifier: 32 of a 64-letter alphabet, 192 bits.
    private static let length = 32
}
