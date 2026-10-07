package import FabricAccount
package import Foundation

/// How one system browser session ended, as the system reports it.
package enum WebAuthSessionEnd: Equatable {
    /// The server redirected to this callback URL.
    case callback(URL)
    /// The user closed the sheet.
    case closedByUser
    /// The system session failed with this error code.
    case failed(code: Int)
}

/// The seam between `SystemWebAuthenticator` and `ASWebAuthenticationSession` (ES 1.4.6): the real starter opens
/// the system sheet, a test starter ends sessions on command, so the authenticator's one-at-a-time rule, its result
/// mapping and its hand-off of callbacks that reach `application(_:open:)` are tested without a browser.
///
/// ```swift
/// let presented = starter.start(request) { end in finish(end) }
/// ```
package protocol WebAuthSessionStarting {
    /// Presents `request.url` and calls `ended` exactly once when the session ends, unless `cancel()` was called
    /// first. Returns `false`, and never calls `ended`, when no window could present the sheet.
    func start(_ request: WebAuthRequest, ended: @escaping @MainActor (WebAuthSessionEnd) -> Void) -> Bool

    /// Closes the sheet of the session started last, without reporting an end.
    func cancel()
}
