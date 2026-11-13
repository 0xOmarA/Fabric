import AuthenticationServices
import FabricAccount
import FabricCore
import Foundation
import Testing

@testable import FabricUI

/// The completion handler of the system browser session (`SystemWebAuthSessionStarter.completion`, the handler of every
/// session `start` makes). AuthenticationServices calls it on a queue of its own (the reply queue of its connection to
/// the browser), not the main queue. A handler isolated to the main actor trapped there in Swift's isolation check and
/// ended the app whenever a session ended (crash report of 2026-11-12 23:35: `closure #1 in
/// SystemWebAuthSessionStarter.start`, `_dispatch_assert_queue_fail`), so the person who closed the browser window lost
/// the app instead of landing on the sign-in page.
///
/// No test may start a system session (it opens the person's default browser), and the system ends an unstarted one
/// only through private API, so the guard is the handler's type: the `@Sendable` nonisolated closure the test holds it
/// as, which a handler isolated to the main actor does not convert to, so such a handler fails to build. The call from
/// a background queue then checks that the end reaches the main thread.
@MainActor
struct SystemWebAuthSessionStarterTests {
    /// Called on a background queue, as the system calls it, the handler reports a closed window as `.closedByUser` and a
    /// redirect as its callback, each on the main thread.
    @Test func theSessionsHandlerRunsOnAnyQueueAndReportsOnTheMainThread() async throws {
        // Arrange
        let callback = try #require(URL(string: "\(Channel.tests.bundleIdentifier):/sso/callback?attempt=a1&loginToken=t1"))
        let cancelled = NSError(domain: ASWebAuthenticationSessionErrorDomain, code: ASWebAuthenticationSessionError.canceledLogin.rawValue)

        // Act
        let closed = await Self.end(afterTheSystemCallsWith: nil, cancelled)
        let returned = await Self.end(afterTheSystemCallsWith: callback, nil)

        // Assert
        #expect(closed == SessionEndSeen(end: .closedByUser, onMainThread: true))
        #expect(returned == SessionEndSeen(end: .callback(callback), onMainThread: true))
    }

    /// What the handler reports after it is called with `url` and `error` on a global queue.
    private static func end(afterTheSystemCallsWith url: URL?, _ error: NSError?) async -> SessionEndSeen {
        await withCheckedContinuation { (continuation: CheckedContinuation<SessionEndSeen, Never>) in
            let handler: @Sendable (URL?, (any Error)?) -> Void = SystemWebAuthSessionStarter.completion { end in
                continuation.resume(returning: SessionEndSeen(end: end, onMainThread: Thread.isMainThread))
            }
            DispatchQueue.global().async {
                handler(url, error)
            }
        }
    }
}

/// An end the handler reported, and whether it arrived on the main thread.
private struct SessionEndSeen: Equatable, Sendable {
    /// The end.
    let end: WebAuthSessionEnd
    /// Whether it was reported on the main thread.
    let onMainThread: Bool
}
