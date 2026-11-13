package import Foundation

/// The system browser sheet the sign-in flows open for OAuth, legacy SSO, UIA fallback pages and
/// account-management URLs (EI 1.9, ES 1.4.6, ES 5.2).
///
/// Declared here, at the lowest level that consumes it (backbone G2), and implemented by FabricUI's
/// `SystemWebAuthenticator` over `ASWebAuthenticationSession`, so FabricAccount never imports
/// AuthenticationServices. Tests use a stand-in that drives tuwunel's native login pages (ES 1.13.4).
///
/// ```swift
/// let claim = CallbackClaim(name: "state", value: attempt.state.text)
/// let request = WebAuthRequest(url: attempt.url, completion: .callback(scheme: channel.bundleIdentifier, claim: claim))
/// switch try await authenticator.authenticate(request) {
/// case .callback(let url): attempt.interpret(callback: url)
/// case .dismissed: throw .cancelled
/// }
/// ```
@MainActor
package protocol WebAuthenticator: Sendable {
    /// Presents `request.url` and returns how the session ended: the callback URL the server redirected to,
    /// or the user's closing of a page that never redirects. One session at a time; a second request while
    /// one is open fails with `.alreadyInProgress`.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult
}

/// One browser session to present.
package struct WebAuthRequest: Sendable, Equatable {
    /// The page to open.
    package let url: URL
    /// What ends the session.
    package let completion: WebAuthCompletion

    /// A session opening `url` that ends as `completion` says.
    package init(url: URL, completion: WebAuthCompletion) {
        self.url = url
        self.completion = completion
    }
}

/// What ends a browser session.
package enum WebAuthCompletion: Sendable, Equatable {
    /// A redirect to `<scheme>:...` (OAuth authorisation and legacy SSO, the bundle identifier as scheme). The sheet's own
    /// redirect ends the session whatever it carries, and the flow checks it; a URL of the scheme that reaches the app
    /// another way (any process can open one with the app) ends it only when it carries `claim`, so an unsolicited or
    /// replayed callback never closes the sheet the person is using.
    case callback(scheme: String, claim: CallbackClaim)
    /// The user closing the sheet: UIA fallback pages and `m.oauth` account-management pages never redirect, so
    /// closing is the completion and the caller resubmits with the UIA session.
    case userDismissal
}

/// What marks a callback as the waiting attempt's own: exactly one query item `name` whose value is the attempt's
/// single-use `value` (the legacy SSO attempt identifier, the OAuth `state`; sso_login.md security consideration 2,
/// RFC 6749 10.12).
package struct CallbackClaim: Sendable, Equatable {
    /// The query item's name.
    package let name: String
    /// The attempt's value.
    package let value: String

    /// The claim of the query item `name` holding `value`.
    package init(name: String, value: String) {
        self.name = name
        self.value = value
    }

    /// Whether `url`'s query carries the item exactly once, with the attempt's value.
    package func isMet(by url: URL) -> Bool {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == name } ?? []
        return items.count == 1 && items.first?.value == value
    }
}

/// How a browser session ended.
package enum WebAuthResult: Sendable, Equatable {
    /// The server redirected to this callback URL.
    case callback(URL)
    /// The user closed a page whose completion is the dismissal.
    case dismissed
}

/// Why a browser session ended without its completion.
package enum WebAuthFailure: Error, Sendable, Equatable {
    /// The user cancelled the sheet of a callback session (`canceledLogin`).
    case cancelledByUser
    /// Another session is open.
    case alreadyInProgress
    /// No window could present the sheet.
    case presentationUnavailable
    /// The system session failed with this error code (shown in the sheet with its code).
    case systemFailure(code: Int)
}
