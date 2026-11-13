package import AppKit
package import AuthenticationServices
package import FabricAccount
internal import Foundation

/// The production `WebAuthSessionStarting`: `ASWebAuthenticationSession` presented over the key window with
/// `prefersEphemeralWebBrowserSession = false`, so the user's existing browser sign-ins are used (ES 1.4.6).
///
/// The callback is the request's own scheme (the bundle identifier). A request that ends by the user closing the
/// sheet never redirects, so it still names the scheme and ends with `canceledLogin`. On a Mac whose default browser is
/// not Safari the session opens in that browser, in the person's own profile, so no test starts one: test copies sign
/// in through the loopback browser (`AppBrowser.loopback`).
///
/// ```swift
/// let authenticator = SystemWebAuthenticator(starter: SystemWebAuthSessionStarter())
/// ```
package final class SystemWebAuthSessionStarter: NSObject, WebAuthSessionStarting, ASWebAuthenticationPresentationContextProviding {
    /// The session started last, kept alive until it ends.
    private var session: ASWebAuthenticationSession?
    /// Which session is current, so the late completion of a cancelled one is dropped.
    private var generations = SessionGenerations()

    /// A starter with no session.
    package override init() {
        super.init()
    }

    /// Presents the sheet over the key window, or returns `false` when there is no window to present over.
    package func start(_ request: WebAuthRequest, ended: @escaping @MainActor (WebAuthSessionEnd) -> Void) -> Bool {
        guard anchorWindow() != nil else {
            return false
        }
        let callback: ASWebAuthenticationSession.Callback
        switch request.completion {
        case .callback(let scheme, _): callback = .customScheme(scheme)
        case .userDismissal: callback = .customScheme(Self.unreachableScheme)
        }
        let generation = generations.begin()
        let started = Self.session(url: request.url, callback: callback) { [weak self] end in
            guard let self, self.generations.end(generation) else {
                return
            }
            self.session = nil
            ended(end)
        }
        started.presentationContextProvider = self
        started.prefersEphemeralWebBrowserSession = false
        session = started
        guard started.start() else {
            generations.cancel()
            session = nil
            return false
        }
        return true
    }

    /// Closes the sheet (in Safari, or the window of the default browser that shows it). The system then reports
    /// `canceledLogin`, which is dropped: the authenticator has stopped waiting for it, and it must not end a session
    /// started after this one.
    package func cancel() {
        generations.cancel()
        session?.cancel()
        session = nil
    }

    /// The window the sheet attaches to.
    package func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchorWindow() ?? ASPresentationAnchor()
    }

    /// The key window, else the first visible one.
    private func anchorWindow() -> NSWindow? {
        NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible }
    }

    /// A session of `url` ending at `callback`, whose end reaches `deliver` on the main actor, however the system ends it.
    package static func session(
        url: URL, callback: ASWebAuthenticationSession.Callback, deliver: @escaping @MainActor (WebAuthSessionEnd) -> Void
    ) -> ASWebAuthenticationSession {
        ASWebAuthenticationSession(url: url, callback: callback, completionHandler: completion(deliver))
    }

    /// The session's completion handler, which hands the end to `deliver` on the main actor.
    ///
    /// AuthenticationServices calls it on a queue of its own (the reply queue of its connection to the browser), so it
    /// must not be isolated to the main actor. A closure written inline in this main-actor class is: the session's
    /// handler type is not `@Sendable`, so the closure inherits the class's isolation, and Swift's isolation check trapped
    /// on that queue (SIGTRAP) before the closure's own hop to the main queue ran, ending the app whenever a session ended,
    /// by its callback or by the person closing the browser window.
    nonisolated package static func completion(
        _ deliver: @escaping @MainActor (WebAuthSessionEnd) -> Void
    ) -> @Sendable (URL?, (any Error)?) -> Void {
        { callbackURL, error in
            let finished = Self.end(callbackURL: callbackURL, error: error)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    deliver(finished)
                }
            }
        }
    }

    /// The end a system completion stands for.
    nonisolated private static func end(callbackURL: URL?, error: (any Error)?) -> WebAuthSessionEnd {
        if let callbackURL {
            return .callback(callbackURL)
        }
        guard let error else {
            return .failed(code: 0)
        }
        let code = (error as NSError).code
        return code == ASWebAuthenticationSessionError.canceledLogin.rawValue ? .closedByUser : .failed(code: code)
    }

    /// A scheme no page redirects to, for sessions that end only when the user closes the sheet.
    private static let unreachableScheme = "fabric-dismissal-only"
}
