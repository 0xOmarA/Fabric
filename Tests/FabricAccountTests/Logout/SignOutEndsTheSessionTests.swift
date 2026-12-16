import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import Foundation
import Testing

/// The sign-out's server step of a password or single sign-on session on a manual clock (H-1, H-4): only an answer that
/// ends the session counts as ended. `401 M_UNKNOWN_TOKEN` with `soft_logout: true` says the access token is merely
/// invalid (expired while the Mac was offline, or soft-logged-out) and the device is still listed, so the journal renews
/// the token with the session's refresh token and ends the session with the new one; while it cannot, it keeps trying at
/// the `mustSucceed` pace and the account is listed as a session the server has not ended. Each order of events is
/// forced by the scripted answers and the clock, never by repeats.
@Suite(.serialized, .scratchDirectory)
struct SignOutEndsTheSessionTests {
    /// The homeserver of the fixture.
    static let homeserver = try! HomeserverURL(validating: "https://example.org")
    /// The renewed access token the server issues.
    static let renewed = "renewed-access-token"
    /// The renewed refresh token the server issues.
    static let renewedRefresh = "renewed-refresh-token"
    /// The answer to a logout under a merely invalid token.
    static let expired = ScriptedAnswer.failure(.rejected(.unknownToken(.soft), status: 401))
    /// The answer to a logout under a token the server does not know: the device is gone.
    static let unknown = ScriptedAnswer.failure(.rejected(.unknownToken(.hard), status: 401))

    /// The token expired before the logout went out: the logout meets `soft_logout`, the journal sends `POST /refresh`
    /// with the stored refresh token, then the logout under the renewed token, which ends the session; the pending-logout
    /// item and the owed row are gone. Counting the first answer as ended would send one logout and no refresh.
    @Test func anExpiredTokenIsRenewedAndTheSessionEndedWithTheNewOne() async throws {
        // Arrange
        let fixture = try await JournalFixture.make(credentials: .legacyRefreshable)
        let sender = ScriptedSender()
        sender.script(.logout, Self.expired)
        sender.script(.refresh, Self.renewal)
        sender.script(.logout, .value(JSONObject()))
        let journal = fixture.journal(sender: sender)
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)

        // Act
        let progress = await journal.resume(fixture.account)

        // Assert
        #expect(progress == .completed(.sessionEnded))
        #expect(
            sender.sessionEndings == [
                .logout(with: JournalFixture.token, of: Self.homeserver), .logout(with: Self.renewed, of: Self.homeserver),
            ])
        #expect(sender.requests(.refresh).map(\.text) == [#"{"refresh_token":"\#(JournalFixture.legacyRefresh)"}"#])
        #expect(sender.requests(.refresh).map(\.scope) == [.anonymous(Self.homeserver)])
        #expect(try await fixture.logouts.lookup(fixture.account) == .noneOwed)
        #expect(fixture.keychain.value(of: fixture.pendingItem) == nil)
        #expect(try await fixture.registry.account(fixture.account) == .confirmedAbsent)
    }

    /// Signed out offline, and the token expired before the network came back: the first attempt fails for want of a
    /// connection and, while the journal waits its 2 s pause, the account is listed as a session the server still
    /// lists, and the failed attempt itself posted `accountsChanged` (counted from the moment the logout was sent, held
    /// at a gate, so the post the sign-out's first step makes is not counted), so Settings reads it; once online the
    /// logout meets `soft_logout`, the token is renewed, the session ends and the listing is empty.
    @Test func offlineAtSignOutThenOnlineAfterTheTokenExpiredStillEndsTheSession() async throws {
        // Arrange
        let fixture = try await JournalFixture.make(credentials: .legacyRefreshable)
        let sender = ScriptedSender()
        let sent = Gate()
        sender.script(.logout, .held(sent, .failure(.connectivity(.noPath))))
        sender.script(.logout, Self.expired)
        sender.script(.refresh, Self.renewal)
        sender.script(.logout, .value(JSONObject()))
        let journal = fixture.journal(sender: sender)
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        let resuming = fixture.time.activity.root("test.resume") { await journal.resume(fixture.account) }
        await fixture.time.settle()
        let postsWhileSending = fixture.signals.posted.count
        let listedWhileSending = try await fixture.logouts.signOutNotices(among: try await fixture.registry.accounts()).map(\.user)

        // Act
        sent.open()
        await fixture.time.settle()
        let listedWhileOffline = try await fixture.logouts.signOutNotices(among: try await fixture.registry.accounts()).map(\.user)
        let postedByTheFailure = Array(fixture.signals.posted.dropFirst(postsWhileSending))
        await fixture.time.advance(by: .seconds(2))
        let progress = await resuming.value

        // Assert
        #expect(sent.arrivals == 1)
        #expect(listedWhileSending == [])
        #expect(listedWhileOffline == [try UserId("@alice:example.org")])
        #expect(postedByTheFailure == [.accountsChanged])
        #expect(progress == .completed(.sessionEnded))
        #expect(sender.sessionEndings.last == .logout(with: Self.renewed, of: Self.homeserver))
        #expect(try await fixture.logouts.signOutNotices(among: try await fixture.registry.accounts()).map(\.user) == [])
        #expect(fixture.keychain.value(of: fixture.pendingItem) == nil)
    }

    /// An account the server soft-logged-out, with no refresh token to renew it: the logout meets `soft_logout` and the
    /// journal does not finish. It keeps the pending-logout item, lists the session as still listed at the server, and
    /// tries again after 2 s; the person then removes the session from another device, the next logout meets an unknown
    /// token, and the journal ends with the session ended and nothing kept.
    @Test func aSoftLoggedOutSessionWithNothingToRenewItKeepsTryingAndIsListed() async throws {
        // Arrange
        let fixture = try await JournalFixture.make(credentials: .legacy)
        let sender = ScriptedSender()
        sender.script(.logout, Self.expired)
        sender.script(.logout, Self.unknown)
        let journal = fixture.journal(sender: sender)
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        let resuming = fixture.time.activity.root("test.resume") { await journal.resume(fixture.account) }
        await fixture.time.settle()

        // Act
        let pause = fixture.time.nextDeadline
        let listed = try await fixture.logouts.signOutNotices(among: try await fixture.registry.accounts()).map(\.user)
        let itemKept = fixture.keychain.value(of: fixture.pendingItem) != nil
        let stage = try await fixture.stage()
        await fixture.time.advance(by: .seconds(2))
        let progress = await resuming.value

        // Assert
        #expect(pause?.after == .seconds(2))
        #expect(listed == [try UserId("@alice:example.org")])
        #expect(itemKept)
        #expect(stage == .loggingOut(.serverLogout))
        #expect(sender.requests(.refresh).isEmpty)
        #expect(progress == .completed(.sessionEnded))
        #expect(sender.sessionEndings.count == 2)
        #expect(fixture.keychain.value(of: fixture.pendingItem) == nil)
    }

    /// The server refuses the renewal: the attempt stays open, made again after the growing pause (2 s, then 4 s),
    /// each time logging out and renewing anew, until a logout meets an unknown token.
    @Test func aRefusedRenewalKeepsTheAttemptOpenAtAGrowingPace() async throws {
        // Arrange
        let fixture = try await JournalFixture.make(credentials: .legacyRefreshable)
        let sender = ScriptedSender()
        sender.script(.logout, Self.expired, times: 2)
        sender.script(.refresh, .failure(.rejected(.unknownToken(.soft), status: 401)), times: 2)
        sender.script(.logout, Self.unknown)
        let journal = fixture.journal(sender: sender)
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        let resuming = fixture.time.activity.root("test.resume") { await journal.resume(fixture.account) }
        await fixture.time.settle()

        // Act
        let first = fixture.time.nextDeadline
        await fixture.time.advance(by: .seconds(2))
        await fixture.time.settle()
        let second = fixture.time.nextDeadline
        let owed = try await fixture.logouts.lookup(fixture.account)
        await fixture.time.advance(by: .seconds(4))
        let progress = await resuming.value

        // Assert
        #expect(first?.after == .seconds(2))
        #expect(second?.after == .seconds(4))
        guard case .owed(let row) = owed else {
            Issue.record("no server logout was owed while the attempt stayed open")
            return
        }
        #expect(row.attempts == 2)
        #expect(row.lastFailure == .failed(.permanent))
        #expect(sender.requests(.refresh).count == 2)
        #expect(progress == .completed(.sessionEnded))
    }

    /// A relaunch between the renewal and the end of the session: the first process renews the token, its next logout
    /// meets a 503, and it is killed during the pause. A new process's journal reads the pending-logout item and ends
    /// the session under the renewed token without another refresh (the server would refuse the old refresh token).
    @Test func aRelaunchAfterTheRenewalEndsTheSessionWithTheRenewedTokens() async throws {
        // Arrange
        let fixture = try await JournalFixture.make(credentials: .legacyRefreshable)
        let first = ScriptedSender()
        first.script(.logout, Self.expired)
        first.script(.refresh, Self.renewal)
        first.script(.logout, .failure(.serverUnavailable(status: 503)))
        let killed = fixture.journal(sender: first)
        _ = try await killed.beginLogout(fixture.account, consent: fixture.consent)
        let resuming = fixture.time.activity.root("test.resume") { await killed.resume(fixture.account) }
        await fixture.time.settle()
        resuming.cancel()
        let interrupted = await resuming.value
        let second = ScriptedSender()
        second.script(.logout, .value(JSONObject()))
        second.script(.refresh, .failure(.rejected(.unknownToken(.soft), status: 401)))

        // Act
        let progress = await fixture.journal(sender: second).resume(fixture.account)

        // Assert
        #expect(interrupted == .waiting(.cancelled))
        #expect(progress == .completed(.sessionEnded))
        #expect(second.sessionEndings == [.logout(with: Self.renewed, of: Self.homeserver)])
        #expect(second.requests(.refresh).isEmpty)
        #expect(fixture.keychain.value(of: fixture.pendingItem) == nil)
    }

    /// The server's answer to `POST /refresh`: the renewed pair.
    static var renewal: ScriptedAnswer {
        .value(RefreshResponse(accessToken: AccessToken(renewed), refreshToken: RefreshToken(renewedRefresh), expiresInMs: 300_000))
    }
}

/// A sign-out step that meets a passing local failure is tried again by the journal's own run loop after its pause
/// (H-3), not only at a relaunch or an unrelated registry change.
@Suite(.serialized, .scratchDirectory)
struct JournalLocalRetryTests {
    /// The wipe lease is refused once (another process held the store a moment longer): the run loop's drive ends
    /// waiting at `wipingLocal` and nothing else is announced. When the 2 s pause ends the loop drives the journal again,
    /// the lease is given and the journal completes.
    @Test func aLocalStepThatHadToWaitIsTriedAgainWhenItsPauseEnds() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        fixture.leases.refuse(with: .store(.busy))
        let journal = fixture.journal(signals: RelaySignals())
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        let loop = fixture.time.activity.root("test.journal.run") { await journal.run() }
        await fixture.time.settle()
        let waiting = try await fixture.stage()
        let pause = fixture.time.nextDeadline
        fixture.leases.grant()

        // Act
        await fixture.time.advance(by: .seconds(2) - .nanoseconds(1))
        let beforeThePauseEnded = try await fixture.stage()
        await fixture.time.advance(by: .nanoseconds(1))
        await fixture.time.settle()
        let row = try await fixture.registry.account(fixture.account)
        loop.cancel()
        await loop.value

        // Assert
        #expect(waiting == .loggingOut(.wipingLocal))
        #expect(pause?.after == .seconds(2))
        #expect(beforeThePauseEnded == .loggingOut(.wipingLocal))
        #expect(row == .confirmedAbsent)
    }
}
