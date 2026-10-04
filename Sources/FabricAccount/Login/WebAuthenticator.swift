package import Foundation

/// The system browser sheet the sign-in flows open for OAuth, legacy SSO, UIA fallback pages and
/// account-management URLs (EI 1.9, ES 1.4.6, ES 5.2).
///
/// Declared here, at the lowest level that consumes it (backbone G2), and implemented by FabricUI's
/// `SystemWebAuthenticator` over `ASWebAuthenticationSession`, so FabricAccount never imports
/// AuthenticationServices. Tests use a stand-in that drives tuwunel's native login pages (ES 1.13.4).
///
/// ```swift
/// let request = WebAuthRequest(url: attempt.url, completion: .callback(scheme: channel.bundleIdentifier))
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
    /// A redirect to `<scheme>:...` (OAuth authorisation and legacy SSO, the bundle identifier as scheme).
    case callback(scheme: String)
    /// The user closing the sheet: UIA fallback pages and `m.oauth` account-management pages never redirect, so
    /// closing is the completion and the caller resubmits with the UIA session.
    case userDismissal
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
