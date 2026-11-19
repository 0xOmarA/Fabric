import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// How a server sign-out that keeps failing ends (EI 1.11, H-4), on the manual clock: it is tried for thirty days, at
/// the `mustSucceed` pace on the first day and then at most hourly, and then stops; or the person stops it with Stop
/// Trying. Either way the kept tokens are destroyed at that moment and Settings says "Fabric could not end this Mac's
/// session at the server" until the notice is dismissed. A sign-out that cannot even try says so, and an OAuth session
/// nothing on this Mac can renew or revoke says at once that it cannot be ended from here.
@Suite(.serialized, .scratchDirectory)
struct SignOutRetryEndsTests {
    /// The answer to a logout under a token that is only expired, which nothing here renews (no refresh token).
    static let expired = ScriptedAnswer.failure(.rejected(.unknownToken(.soft), status: 401))
    /// Thirty days.
    static let thirtyDays = Duration.seconds(30 * 24 * 3_600)
    /// A day.
    static let day = Duration.seconds(24 * 3_600)

    /// The session stays listed for good: on the first day the attempts come at the `mustSucceed` pace (pauses up to five
    /// minutes, about 290 attempts), on the second about hourly (about 24); at thirty days the journal stops with the "could not end" notice, the pending-logout item is gone, and no
    /// logout is sent afterwards.
    @Test func afterThirtyDaysFabricStopsTryingDestroysTheTokensAndSaysSo() async throws {
        // Arrange
        let fixture = try await JournalFixture.make(credentials: .legacy)
        let sender = ScriptedSender()
        sender.script(.logout, Self.expired, times: 5_000)
        let journal = fixture.journal(sender: sender)
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        let resuming = fixture.time.activity.root("test.resume") { await journal.resume(fixture.account) }
        await fixture.time.settle()

        // Act
        await fixture.time.advance(by: Self.day)
        let duringTheFirstDay = sender.requests(.logout).count
        await fixture.time.advance(by: Self.day)
        let duringTheSecondDay = sender.requests(.logout).count - duringTheFirstDay
        await fixture.time.advance(by: Self.thirtyDays)
        let progress = await resuming.value
        let sent = sender.requests(.logout).count
        let notices = try await fixture.logouts.signOutNotices(among: try await fixture.registry.accounts())

        // Assert
        #expect(duringTheFirstDay >= 280 && duringTheFirstDay <= 300, "\(duringTheFirstDay) attempts on the first day")
        #expect(duringTheSecondDay >= 23 && duringTheSecondDay <= 26, "\(duringTheSecondDay) attempts on the second day")
        #expect(progress == .completed(.abandoned(.gaveUp)))
        #expect(fixture.keychain.value(of: fixture.pendingItem) == nil)
        #expect(try await fixture.registry.account(fixture.account) == .confirmedAbsent)
        #expect(notices == [SignOutNotice(account: fixture.account, user: try UserId("@alice:example.org"), kind: .gaveUp)])
        #expect(sent > 900 && sent < 1_100, "\(sent) attempts in thirty days")
        #expect(sender.requests(.logout).count == sent)
    }

    /// Stop Trying while the journal waits out its pause: the tokens are destroyed and the rows removed with the notice
    /// at once; when the pause ends the waiting drive finds nothing owed and sends nothing more; Dismiss removes the
    /// notice.
    @Test func stopTryingDestroysTheTokensAtOnceAndTheWaitingDriveSendsNothingMore() async throws {
        // Arrange
        let fixture = try await JournalFixture.make(credentials: .legacy)
        let sender = ScriptedSender()
        sender.script(.logout, Self.expired, times: 10)
        let journal = fixture.journal(sender: sender)
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        let resuming = fixture.time.activity.root("test.resume") { await journal.resume(fixture.account) }
        await fixture.time.settle()
        let listedWhileTrying = try await fixture.logouts.signOutNotices(among: try await fixture.registry.accounts()).map(\.kind)

        // Act
        let stopped = await journal.stopTrying(fixture.account)
        let itemAfterStop = fixture.keychain.value(of: fixture.pendingItem)
        let notices = try await fixture.logouts.signOutNotices(among: try await fixture.registry.accounts()).map(\.kind)
        await fixture.time.advance(by: .seconds(600))
        let progress = await resuming.value
        try await journal.dismissNotice(fixture.account)
        let afterDismiss = try await fixture.logouts.signOutNotices(among: try await fixture.registry.accounts())

        // Assert
        #expect(listedWhileTrying == [.stillTrying])
        #expect(stopped == .stopped)
        #expect(itemAfterStop == nil)
        #expect(notices == [.gaveUp])
        #expect(progress == .completed(.notPossible))
        #expect(sender.requests(.logout).count == 1)
        #expect(afterDismiss == [])
    }

    /// The store's sealing key is gone, so no token can be read: the sign-out completes locally and says once that the
    /// server's session could not be ended, until dismissed; nothing is sent.
    @Test func aSignOutThatCannotEvenTrySaysSo() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        fixture.keychain.removeBehindTheBack(fixture.custody.item)
        let journal = fixture.journal()
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)

        // Act
        let progress = await journal.resume(fixture.account)
        let notices = try await fixture.logouts.signOutNotices(among: try await fixture.registry.accounts()).map(\.kind)

        // Assert
        #expect(progress == .completed(.notPossible))
        #expect(notices == [.couldNotTry])
        #expect(fixture.sender.requests.isEmpty)
    }

    /// An OAuth session whose server named no revocation endpoint, with an expired token: its logout meets
    /// `soft_logout`, nothing here can renew the token, so the journal ends at once with the "cannot be ended from this
    /// Mac" notice instead of trying for a month.
    @Test func anOAuthSessionNothingHereCanEndSaysSoAtOnce() async throws {
        // Arrange
        let fixture = try await JournalFixture.make(credentials: .oauthWithoutRevocation)
        let sender = ScriptedSender()
        sender.script(.logout, Self.expired, times: 5)
        let journal = fixture.journal(sender: sender)
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)

        // Act
        let progress = await journal.resume(fixture.account)
        let notices = try await fixture.logouts.signOutNotices(among: try await fixture.registry.accounts()).map(\.kind)

        // Assert
        #expect(progress == .completed(.abandoned(.notFromThisMac)))
        #expect(notices == [.notFromThisMac])
        #expect(sender.requests(.logout).count == 1)
        #expect(fixture.keychain.value(of: fixture.pendingItem) == nil)
    }
}
