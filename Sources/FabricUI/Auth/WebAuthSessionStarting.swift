package import FabricAccount
package import Foundation

/// How one system browser session ended, as the system reports it.
nonisolated package enum WebAuthSessionEnd: Equatable, Sendable {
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

/// Which system session is current (`SystemWebAuthSessionStarter`): every start makes a new generation and a cancel ends
/// the current one, so the completion of a session the app cancelled, or of one a newer start replaced, is recognised
/// and dropped instead of ending the session that came after it. `ASWebAuthenticationSession` calls its completion with
/// `canceledLogin` after `cancel()`, which `WebAuthSessionStarting` says the authenticator never hears.
nonisolated package struct SessionGenerations: Sendable, Equatable {
    /// The generation of the session started last.
    private var current = 0
    /// Whether that session is still open: started and neither ended nor cancelled.
    private var open = false

    /// No session yet.
    package init() {}

    /// A new session starts; its generation.
    package mutating func begin() -> Int {
        current &+= 1
        open = true
        return current
    }

    /// The app cancelled the session started last.
    package mutating func cancel() {
        open = false
    }

    /// The session of `generation` ended: whether its end is to be reported (it is the current session and was not
    /// cancelled). Reporting closes it, so a second end of the same session is dropped too.
    package mutating func end(_ generation: Int) -> Bool {
        guard open, generation == current else {
            return false
        }
        open = false
        return true
    }
}

