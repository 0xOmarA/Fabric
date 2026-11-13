import FabricAccount
import FabricCore
import Foundation
import Testing

@testable import FabricUI

/// A session starter the test ends on command, standing in for `ASWebAuthenticationSession` (ES 1.4.6).
@MainActor
final class ScriptedSessionStarter: WebAuthSessionStarting {
    /// Whether a window can present the sheet.
    var canPresent = true
    /// The requests presented, in order.
    private(set) var presented: [WebAuthRequest] = []
    /// How often the sheet was closed by Fabric.
    private(set) var cancellations = 0
    /// Reports the end of the session started last.
    private var ended: (@MainActor (WebAuthSessionEnd) -> Void)?
    /// A test waiting for a presentation, and how many presentations it waits for.
    private var started: (continuation: CheckedContinuation<Void, Never>, count: Int)?

    /// Records the request; ends nothing until the test calls `end(_:)`.
    func start(_ request: WebAuthRequest, ended: @escaping @MainActor (WebAuthSessionEnd) -> Void) -> Bool {
        guard canPresent else {
            return false
        }
        presented.append(request)
        self.ended = ended
        if let started, presented.count >= started.count {
            self.started = nil
            started.continuation.resume()
        }
        return true
    }

    /// Counts the close.
    func cancel() {
        cancellations += 1
    }

    /// Returns once `count` requests were presented.
    func waitUntilPresented(count: Int = 1) async {
        if presented.count >= count {
            return
        }
        await withCheckedContinuation { started = ($0, count) }
    }

    /// Ends the session started last, the way the system would.
    func end(_ end: WebAuthSessionEnd) {
        ended?(end)
    }
}

/// `SystemWebAuthenticator`: one session at a time, result mapping, and callbacks delivered through the app.
@MainActor
struct SystemWebAuthenticatorTests {
    /// The callback scheme of the scenarios.
    private static let scheme = Channel.tests.bundleIdentifier

    /// A request that ends with a redirect to the scheme.
    private static let callbackRequest = WebAuthRequest(
        url: URL(string: "https://example.org/sso")!, completion: .callback(scheme: scheme, claim: CallbackClaim(name: "attempt", value: "attempt-1")))

    /// A request that ends when the user closes the sheet.
    private static let dismissalRequest = WebAuthRequest(url: URL(string: "https://example.org/fallback")!, completion: .userDismissal)

    /// Runs one authentication and reports how it ended.
    private static func outcome(_ authenticator: SystemWebAuthenticator, _ request: WebAuthRequest) async -> Result<WebAuthResult, WebAuthFailure> {
        do throws(WebAuthFailure) {
            return .success(try await authenticator.authenticate(request))
        } catch {
            return .failure(error)
        }
    }

    /// The callback the server redirects to.
    private static let callbackURL = URL(string: "\(Channel.tests.bundleIdentifier):/sso/callback?attempt=attempt-1&loginToken=abc")!

    /// A redirect ends a callback session with the URL it carried.
    @Test func redirectEndsACallbackSessionWithItsURL() async {
        // Arrange
        let starter = ScriptedSessionStarter()
        let authenticator = SystemWebAuthenticator(starter: starter)
        async let result = Self.outcome(authenticator, Self.callbackRequest)
        await starter.waitUntilPresented()

        // Act
        starter.end(.callback(Self.callbackURL))

        // Assert
        #expect(await result == .success(.callback(Self.callbackURL)))
        #expect(starter.presented == [Self.callbackRequest])
    }

    /// Closing the sheet of a callback session is a cancellation by the user.
    @Test func closingACallbackSessionFailsAsCancelledByUser() async {
        // Arrange
        let starter = ScriptedSessionStarter()
        let authenticator = SystemWebAuthenticator(starter: starter)
        async let result = Self.outcome(authenticator, Self.callbackRequest)
        await starter.waitUntilPresented()

        // Act
        starter.end(.closedByUser)

        // Assert
        #expect(await result == .failure(.cancelledByUser))
    }

    /// Closing the sheet of a dismissal session is its completion.
    @Test func closingADismissalSessionCompletesAsDismissed() async {
        // Arrange
        let starter = ScriptedSessionStarter()
        let authenticator = SystemWebAuthenticator(starter: starter)
        async let result = Self.outcome(authenticator, Self.dismissalRequest)
        await starter.waitUntilPresented()

        // Act
        starter.end(.closedByUser)

        // Assert
        #expect(await result == .success(.dismissed))
    }

    /// A system failure keeps its code for the sheet to show.
    @Test func systemFailureCarriesItsCode() async {
        // Arrange
        let starter = ScriptedSessionStarter()
        let authenticator = SystemWebAuthenticator(starter: starter)
        async let result = Self.outcome(authenticator, Self.callbackRequest)
        await starter.waitUntilPresented()

        // Act
        starter.end(.failed(code: 7))

        // Assert
        #expect(await result == .failure(.systemFailure(code: 7)))
    }

    /// A request while a session is open fails at once and leaves the open session alone.
    @Test func secondRequestFailsAlreadyInProgressAndKeepsTheFirstSession() async {
        // Arrange
        let starter = ScriptedSessionStarter()
        let authenticator = SystemWebAuthenticator(starter: starter)
        async let first = Self.outcome(authenticator, Self.callbackRequest)
        await starter.waitUntilPresented()

        // Act
        let second = await Self.outcome(authenticator, Self.dismissalRequest)
        starter.end(.callback(Self.callbackURL))

        // Assert
        #expect(second == .failure(.alreadyInProgress))
        #expect(await first == .success(.callback(Self.callbackURL)))
        #expect(starter.presented.count == 1)
    }

    /// Without a window to present over the request fails as unavailable, and the next request is accepted.
    @Test func requestWithoutAWindowFailsPresentationUnavailableAndFreesTheAuthenticator() async {
        // Arrange
        let starter = ScriptedSessionStarter()
        starter.canPresent = false
        let authenticator = SystemWebAuthenticator(starter: starter)

        // Act
        let refused = await Self.outcome(authenticator, Self.callbackRequest)
        starter.canPresent = true
        async let retry = Self.outcome(authenticator, Self.callbackRequest)
        await starter.waitUntilPresented()
        starter.end(.callback(Self.callbackURL))

        // Assert
        #expect(refused == .failure(.presentationUnavailable))
        #expect(await retry == .success(.callback(Self.callbackURL)))
    }

    /// A callback that reaches the app instead of the session ends the pending session and closes its sheet.
    @Test func callbackDeliveredThroughTheAppEndsThePendingSession() async {
        // Arrange
        let starter = ScriptedSessionStarter()
        let authenticator = SystemWebAuthenticator(starter: starter)
        async let result = Self.outcome(authenticator, Self.callbackRequest)
        await starter.waitUntilPresented()

        // Act
        let taken = authenticator.handleOpened(Self.callbackURL)

        // Assert
        #expect(taken)
        #expect(await result == .success(.callback(Self.callbackURL)))
        #expect(starter.cancellations == 1)
    }

    /// A URL of another scheme, or one that arrives with no session open, is ignored.
    @Test func foreignOrUnexpectedURLsAreNotTaken() async {
        // Arrange
        let starter = ScriptedSessionStarter()
        let authenticator = SystemWebAuthenticator(starter: starter)
        let idle = authenticator.handleOpened(Self.callbackURL)
        async let result = Self.outcome(authenticator, Self.callbackRequest)
        await starter.waitUntilPresented()

        // Act
        let foreign = authenticator.handleOpened(URL(string: "other.app:/sso/callback?loginToken=abc")!)
        starter.end(.callback(Self.callbackURL))

        // Assert
        #expect(!idle)
        #expect(!foreign)
        #expect(await result == .success(.callback(Self.callbackURL)))
        #expect(starter.cancellations == 0)
    }

    /// While a session waits, URLs of its scheme that do not carry its claim exactly (none, another attempt's, the
    /// attempt's twice) are not taken when another process opens them with the app: the sheet stays open, and the session
    /// still ends with the sheet's own callback.
    @Test func openedURLsWithoutTheSessionsClaimLeaveTheSheetOpen() async {
        // Arrange
        let starter = ScriptedSessionStarter()
        let authenticator = SystemWebAuthenticator(starter: starter)
        async let result = Self.outcome(authenticator, Self.callbackRequest)
        await starter.waitUntilPresented()
        let unclaimed = [
            "\(Channel.tests.bundleIdentifier):/sso/callback?loginToken=made-up",
            "\(Channel.tests.bundleIdentifier):/sso/callback?attempt=attempt-2&loginToken=made-up",
            "\(Channel.tests.bundleIdentifier):/sso/callback?attempt=attempt-1&attempt=attempt-2&loginToken=made-up",
        ].compactMap(URL.init(string:))

        // Act
        let taken = unclaimed.map { authenticator.handleOpened($0) }
        starter.end(.callback(Self.callbackURL))

        // Assert
        #expect(taken == [false, false, false])
        #expect(starter.cancellations == 0)
        #expect(await result == .success(.callback(Self.callbackURL)))
    }

    /// Cancelling the call that waits on the sheet (the sign-in's Cancel) closes the sheet and ends the call as
    /// `.cancelledByUser`, and the authenticator is free at once: the next sign-in opens its own sheet instead of
    /// failing `.alreadyInProgress` behind a window nobody can finish.
    @Test func cancellingTheWaitingCallClosesTheSheetAndFreesTheAuthenticator() async {
        // Arrange
        let starter = ScriptedSessionStarter()
        let authenticator = SystemWebAuthenticator(starter: starter)
        let waiting = Task { await Self.outcome(authenticator, Self.callbackRequest) }
        await starter.waitUntilPresented()

        // Act
        waiting.cancel()
        let cancelled = await waiting.value
        let closes = starter.cancellations
        async let retry = Self.outcome(authenticator, Self.callbackRequest)
        await starter.waitUntilPresented(count: 2)
        starter.end(.callback(Self.callbackURL))

        // Assert
        #expect(cancelled == .failure(.cancelledByUser))
        #expect(closes == 1)
        #expect(await retry == .success(.callback(Self.callbackURL)))
        #expect(starter.presented.count == 2)
    }

    /// The app quitting closes an open sheet and ends the call that waits on it as `.cancelledByUser`; with no sheet
    /// open it does nothing.
    @Test func closingTheSessionClosesTheSheetAndEndsTheWaitingCall() async {
        // Arrange
        let starter = ScriptedSessionStarter()
        let authenticator = SystemWebAuthenticator(starter: starter)
        authenticator.closeSession()
        let idleCloses = starter.cancellations
        async let result = Self.outcome(authenticator, Self.callbackRequest)
        await starter.waitUntilPresented()

        // Act
        authenticator.closeSession()

        // Assert
        #expect(idleCloses == 0)
        #expect(await result == .failure(.cancelledByUser))
        #expect(starter.cancellations == 1)
    }
}

/// `SessionGenerations`: the completion the system reports for a session the app cancelled, or for one a newer start
/// replaced, is dropped, so it never ends the session that came after it.
struct SessionGenerationsTests {
    /// A session's own end is reported once.
    @Test func aSessionsEndIsReportedOnce() {
        // Arrange
        var generations = SessionGenerations()
        let session = generations.begin()

        // Act
        let first = generations.end(session)
        let second = generations.end(session)

        // Assert
        #expect(first)
        #expect(!second)
    }

    /// After a cancel, the cancelled session's `canceledLogin` is dropped, and the next session still ends normally.
    @Test func theEndOfACancelledSessionIsDroppedAndTheNextOneEnds() {
        // Arrange
        var generations = SessionGenerations()
        let cancelled = generations.begin()
        generations.cancel()
        let next = generations.begin()

        // Act
        let late = generations.end(cancelled)
        let own = generations.end(next)

        // Assert
        #expect(!late)
        #expect(own)
    }

    /// A session replaced by a newer start without a cancel never ends the newer one.
    @Test func theEndOfAReplacedSessionIsDropped() {
        // Arrange
        var generations = SessionGenerations()
        let replaced = generations.begin()
        let current = generations.begin()

        // Act
        let late = generations.end(replaced)
        let own = generations.end(current)

        // Assert
        #expect(!late)
        #expect(own)
    }
}
