package import FabricAccount
package import Foundation

/// The system browser sheet for OAuth, legacy SSO, UIA fallback pages and account-management pages (ES 1.4.6,
/// EI 1.9): `WebAuthenticator` over `ASWebAuthenticationSession`, with the bundle identifier as the callback scheme.
///
/// One session runs at a time; a second request fails `.alreadyInProgress` without touching the first. A session
/// that asks for a callback ends with it, and the user closing the sheet is `.cancelledByUser`; a session that asks
/// for `.userDismissal` (UIA fallback pages, `m.oauth`) ends when the user closes the sheet, whatever else
/// happened. A callback that reaches `application(_:open:)` instead (the scheme is declared in the bundle too) is
/// handed to the pending session through `handleOpened(_:)` and ignored when none waits or the scheme differs.
/// Anything else maps to a typed failure the sheet shows with its code. `AuthenticationServices` is imported only in
/// `SystemWebAuthSessionStarter` (G5); this class has no dependency on it, so its rules are unit tested.
///
/// ```swift
/// let authenticator = SystemWebAuthenticator(starter: SystemWebAuthSessionStarter())
/// let result = try await authenticator.authenticate(WebAuthRequest(url: url, completion: .callback(scheme: id)))
/// ```
@MainActor
package final class SystemWebAuthenticator: WebAuthenticator {
    /// Opens the system sheet.
    private let starter: any WebAuthSessionStarting
    /// The session in progress, if any.
    private var pending: PendingSession?

    /// An authenticator that opens sessions through `starter`.
    package init(starter: any WebAuthSessionStarting) {
        self.starter = starter
    }

    /// Presents `request.url` and returns how the session ended.
    package func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        guard pending == nil else {
            throw .alreadyInProgress
        }
        let end = await withCheckedContinuation { (continuation: CheckedContinuation<WebAuthSessionEnd?, Never>) in
            pending = PendingSession(request: request, continuation: continuation)
            let presented = starter.start(request) { [weak self] end in
                self?.finish(with: end)
            }
            if !presented {
                finish(with: nil)
            }
        }
        pending = nil
        guard let end else {
            throw .presentationUnavailable
        }
        return try Self.result(of: end, for: request.completion)
    }

    /// Hands a URL that `application(_:open:)` received to the pending session. Returns whether the session took it:
    /// only a callback session whose scheme matches does, and its sheet is closed.
    @discardableResult
    package func handleOpened(_ url: URL) -> Bool {
        guard let pending, case .callback(let scheme) = pending.request.completion,
            url.scheme?.lowercased() == scheme.lowercased()
        else {
            return false
        }
        starter.cancel()
        finish(with: .callback(url))
        return true
    }

    /// Ends the pending session once; a later end of the same session is ignored.
    private func finish(with end: WebAuthSessionEnd?) {
        guard let session = pending?.continuation else {
            return
        }
        pending?.continuation = nil
        session.resume(returning: end)
    }

    /// The result or failure a session end stands for under the request's completion.
    private static func result(of end: WebAuthSessionEnd, for completion: WebAuthCompletion) throws(WebAuthFailure) -> WebAuthResult {
        switch (end, completion) {
        case (.callback(let url), .callback): .callback(url)
        case (.callback, .userDismissal), (.closedByUser, .userDismissal): .dismissed
        case (.closedByUser, .callback): throw .cancelledByUser
        case (.failed(let code), _): throw .systemFailure(code: code)
        }
    }
}

/// The session a `SystemWebAuthenticator` is waiting for.
private struct PendingSession {
    /// What was asked for.
    let request: WebAuthRequest
    /// Resumes the caller; `nil` once the session ended, so it ends exactly once.
    var continuation: CheckedContinuation<WebAuthSessionEnd?, Never>?

    /// A pending session of `request`.
    init(request: WebAuthRequest, continuation: CheckedContinuation<WebAuthSessionEnd?, Never>) {
        self.request = request
        self.continuation = continuation
    }
}
