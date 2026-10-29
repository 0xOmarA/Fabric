import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The logout journal's server step for an OAuth session on a manual clock (EI 1.11; RFC 7009; CR-W4-12): the step is
/// the tokens' revocation, retried by the journal's own backoff, and never the legacy `POST /logout`.
@Suite(.serialized, .scratchDirectory)
struct JournalRevocationTests {
    /// The access token's revocation meets a 503, which records one owed attempt; when the `mustSucceed` policy's
    /// first 2 s backoff ends, the access token and then the refresh token are revoked with the stored client ID, the
    /// step completes once, and no `POST /logout` is ever sent. The double answers a legacy logout the same way, so a
    /// journal that ended the session with one would complete too and fail on the requests sent.
    @Test func anOAuthRevocationThatFailedTransientlyIsRetriedByTheJournal() async throws {
        // Arrange
        let fixture = try await JournalFixture.make(credentials: .oauth)
        let sender = ScriptedSender()
        sender.script(.oauthRevoke, .failure(.serverUnavailable(status: 503)))
        sender.script(.oauthRevoke, .value(EmptyResponse()), times: 2)
        sender.script(.logout, .failure(.serverUnavailable(status: 503)))
        sender.script(.logout, .value(JSONObject()))
        let journal = fixture.journal(sender: sender)
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        let resuming = fixture.time.activity.root("test.resume") { await journal.resume(fixture.account) }
        await fixture.time.continuous.sleepers(atLeast: 1)
        let homeserver = try HomeserverURL(validating: "https://example.org")
        let endpoint = try #require(JournalFixture.oauthSession.revocationEndpoint)

        // Act
        let owedWhileWaiting = try await fixture.logouts.lookup(fixture.account)
        let sentWhileWaiting = sender.sessionEndings
        await fixture.time.advance(by: .seconds(2))
        let progress = await resuming.value

        // Assert
        let access = RequestShape.revocation(of: JournalFixture.token, hint: "access_token", clientId: "client-1", at: endpoint, for: homeserver)
        let refresh = RequestShape.revocation(
            of: JournalFixture.oauthRefresh, hint: "refresh_token", clientId: "client-1", at: endpoint, for: homeserver)
        #expect(progress == .completed(.sessionEnded))
        guard case .owed(let owed) = owedWhileWaiting else {
            Issue.record("no server logout was owed while the retry waited")
            return
        }
        #expect(owed.attempts == 1)
        #expect(owed.lastFailure == .failed(.serverTransient))
        #expect(sentWhileWaiting == [access])
        #expect(sender.sessionEndings == [access, access, refresh])
        #expect(try await fixture.logouts.lookup(fixture.account) == .noneOwed)
        #expect(fixture.keychain.value(of: fixture.pendingItem) == nil)
    }
}
