import FabricAPI
import FabricAccount
import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The owner's `TokenRefresher` over a real account store and a scripted coordinator (EI 1.10; C57, C58, attacks
/// R1-B11, R1-P12). The store is sealed with a fixed key (`RefresherFixture`), so no Keychain deadline stands between
/// the fixture and its rows, and every wait is on the fixture's manual clock. Weaker oracle: the server answers are
/// scripted from the specification and tuwunel's documented behaviour; the integration suite checks the same sequences
/// against tuwunel itself.
@Suite(.scratchDirectory)
struct TokenRefresherOutcomeTests {
    /// Five rejections of one generation while the refresh is on the wire join it: once every caller is parked, the
    /// server has seen exactly one request; after the answer all five get generation 1, and one commit holds both new
    /// tokens, the new schedule and `refresh_state` idle.
    @Test func fiveRejectionsOfOneGenerationJoinTheRefreshOnTheWireAndCommitItOnce() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        let gate = Gate()
        fixture.sender.script(.refresh, .held(gate, RefresherFixture.refreshed("access-1", "refresh-1")))
        let refresher = fixture.refresher
        let callers = (0..<5).map { index in
            fixture.time.activity.root("test.rejection.\(index)") { await refresher.refresh(after: .initial) }
        }
        await gate.waitForArrivals(1)
        await fixture.time.settle()

        // Act
        let sentWhileJoined = gate.arrivals
        gate.open()
        var outcomes: [RefreshOutcome] = []
        for caller in callers {
            outcomes.append(await caller.value)
        }
        let row = try await fixture.row()
        await fixture.writer.release()

        // Assert
        let next = try CredentialGeneration(1)
        #expect(sentWhileJoined == 1)
        #expect(outcomes == Array(repeating: .refreshed(next), count: 5))
        #expect(fixture.sender.requests(.refresh).count == 1)
        #expect(fixture.sender.requests(.refresh).first?.text == #"{"refresh_token":"refresh-0"}"#)
        #expect(row.generation == next)
        #expect(row.access == AccessToken("access-1"))
        #expect(row.refresh == .issued(RefreshToken("refresh-1")))
        #expect(row.refreshState == .idle)
        #expect(
            row.schedule
                == .scheduled(
                    RefreshSchedule(dueAt: ServerInstant(milliseconds: 1_160_000), expiresAt: ServerInstant(milliseconds: 1_220_000))))
    }

    /// A rejection of a generation already replaced is answered with the stored one and sends nothing.
    @Test func aRejectionOfAnAlreadyReplacedGenerationIsAnsweredWithTheStoredOneAndSendsNothing() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))
        let first = await fixture.refresher.refresh(after: .initial)

        // Act
        let outcome = await fixture.refresher.refresh(after: .initial)
        await fixture.writer.release()

        // Assert
        #expect(first == .refreshed(try CredentialGeneration(1)))
        #expect(outcome == .refreshed(try CredentialGeneration(1)))
        #expect(fixture.sender.requests(.refresh).count == 1)
    }

    /// 503, a refused connection and an HTML 502 never end the session: each is `retryLater` with its failure, the
    /// registry stays `active`, the tokens stay, and the refresh stays marked in flight for a replay (C58). Each attempt
    /// comes after the pace the one before it set (`RefreshPaceTests`).
    @Test func transientRefreshFailuresRetryLaterAndKeepTheSessionTokensAndInFlightMark() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        let failures: [NetworkFailure] = [
            .serverUnavailable(status: 503), .connectivity(.refused), .serverUnavailable(status: 502),
        ]
        failures.forEach { fixture.sender.script(.refresh, .failure($0)) }

        // Act
        var outcomes: [RefreshOutcome] = []
        for _ in failures {
            outcomes.append(await fixture.refresher.refresh(after: .initial))
            await fixture.time.advance(by: .seconds(2))
        }
        let row = try await fixture.row()
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(outcomes == failures.map(RefreshOutcome.retryLater))
        #expect(fixture.sender.requests(.refresh).count == 3)
        #expect(stage == .active)
        #expect(row.generation == .initial)
        #expect(row.access == AccessToken("access-0"))
        #expect(row.refresh == .issued(RefreshToken("refresh-0")))
        #expect(row.refreshState == .inFlight)
    }

    /// An answer lost after sending is resent at once with the same refresh token, and the second answer is
    /// committed.
    @Test func aRefreshAnswerLostAfterSendingIsResentAtOnceWithTheSameRefreshToken() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, .failure(.outcomeUnknown(.timedOutAfterSend)))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))

        // Act
        let outcome = await fixture.refresher.refresh(after: .initial)
        let row = try await fixture.row()
        await fixture.writer.release()

        // Assert
        #expect(outcome == .refreshed(try CredentialGeneration(1)))
        #expect(fixture.sender.requests(.refresh).map(\.text) == Array(repeating: #"{"refresh_token":"refresh-0"}"#, count: 2))
        #expect(row.access == AccessToken("access-1"))
    }

    /// `M_UNKNOWN_TOKEN` with `soft_logout: true` on the refresh soft-logs the account out and keeps every token
    /// (C58, A5); a second call answers the same end without another request.
    @Test func aSoftUnknownTokenAnswerToTheRefreshSoftLogsOutAndKeepsBothTokens() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, .failure(.rejected(.unknownToken(.soft), status: 401)))

        // Act
        let outcome = await fixture.refresher.refresh(after: .initial)
        let again = await fixture.refresher.refresh(after: .initial)
        let row = try await fixture.row()
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(outcome == .ended(.softLoggedOut(.refreshTokenExpired)))
        #expect(again == .ended(.softLoggedOut(.refreshTokenExpired)))
        #expect(stage == .softLoggedOut(.refreshTokenExpired))
        #expect(row.access == AccessToken("access-0"))
        #expect(row.refresh == .issued(RefreshToken("refresh-0")))
        #expect(fixture.sender.requests(.refresh).count == 1)
    }

    /// A guest's refresh is refused and `whoami` rejects its token hard while its upgrade journal cannot be read (a row
    /// the store cannot decode): the session ends softly as an interrupted upgrade, never as a revoked device, since the
    /// server may have replaced the token during an upgrade and a retired row is never owned again. A member's account
    /// in the same state is retired as revoked, as before.
    @Test(.timeLimit(.minutes(1)), arguments: [AccountAccess.guest, .member])
    func aRejectionWhileTheUpgradeJournalIsUnreadableEndsAGuestSoftly(_ access: AccountAccess) async throws {
        // Arrange
        let fixture = try await RefresherFixture.make(access: access)
        _ = try await fixture.writer.write(.commandImport(TraceID.random()), context: CustodyFixture.context) { txn throws(StoreFailure) in
            try txn.execute(UndecodableUpgradeRow.write, NoBindings(), effect: .bookkeeping)
        }
        fixture.sender.script(.refresh, .failure(.rejected(.unknownToken(.hard), status: 401)))
        fixture.sender.script(.getTokenOwner, .failure(.rejected(.unknownToken(.hard), status: 401)))

        // Act
        let outcome = await fixture.refresher.refresh(after: .initial)
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        let guest = access == .guest
        #expect(outcome == .ended(guest ? .softLoggedOut(.upgradeInterrupted) : .deviceRevoked(.hardLogout)))
        #expect(stage == (guest ? .softLoggedOut(.upgradeInterrupted) : .retired(.deviceRevoked(.hardLogout))))
    }

    /// The server ends the session while the registry row cannot be read (a row the registry cannot decode): the end is
    /// not lost. A record waits on the clock, nothing is tried before 2 s, and at 2 s, the row readable again, the
    /// account is retired as revoked. Before, the failure was only logged and the account stayed `active` until a
    /// relaunch, with nothing syncing and no "Sign in again".
    @Test(.timeLimit(.minutes(1)))
    func aSessionEndTheRegistryFailedToRecordIsRecordedAgainAtTwoSeconds() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, .failure(.rejected(.unknownToken(.hard), status: 401)))
        fixture.sender.script(.getTokenOwner, .failure(.rejected(.unknownToken(.hard), status: 401)))
        try Self.setRegistryUser("not a user id", of: fixture)
        let outcome = await fixture.refresher.refresh(after: .initial)
        try #require(await fixture.refresher.registryRecordPending, "the failed record left no retry waiting on the clock")
        await fixture.time.continuous.sleepers(atLeast: 1)

        // Act
        try Self.setRegistryUser("@alice:example.org", of: fixture)
        await fixture.time.advance(by: .seconds(2) - .milliseconds(1))
        let justBefore = try await fixture.stage()
        await fixture.time.advance(by: .milliseconds(1))
        await fixture.time.settle()
        let stage = try await fixture.stage()
        let pending = await fixture.refresher.registryRecordPending
        await fixture.writer.release()

        // Assert
        #expect(outcome == .ended(.deviceRevoked(.hardLogout)))
        #expect(justBefore == .active)
        #expect(stage == .retired(.deviceRevoked(.hardLogout)))
        #expect(pending == false)
    }

    /// Writes `user` into the fixture account's registry row straight into `registry.sqlite`.
    private static func setRegistryUser(_ user: String, of fixture: RefresherFixture) throws {
        let connection = try SQLiteConnection(path: fixture.paths.registry.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        try connection.execute("UPDATE account SET user_id = '\(user)' WHERE account_key = '\(fixture.account.rawValue)'")
    }

    /// A refused refresh token is confirmed with `whoami` on the current access token: a hard rejection there retires
    /// the account as revoked; the confirmation carries the stored token, outside the credential store.
    @Test func aRefusedRefreshTokenConfirmedByWhoamiRetiresTheAccountAsRevoked() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, .failure(.rejected(.unknownToken(.hard), status: 401)))
        fixture.sender.script(.getTokenOwner, .failure(.rejected(.unknownToken(.hard), status: 401)))

        // Act
        let outcome = await fixture.refresher.refresh(after: .initial)
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(outcome == .ended(.deviceRevoked(.hardLogout)))
        #expect(stage == .retired(.deviceRevoked(.hardLogout)))
        #expect(fixture.sender.requests(.getTokenOwner).count == 1)
        let confirmation = fixture.sender.requests(.getTokenOwner).first
        guard case .provisional(let credential) = confirmation?.scope else {
            Issue.record("expected the confirmation to carry the stored token, got \(String(describing: confirmation?.scope))")
            return
        }
        #expect(credential.token == AccessToken("access-0"))
    }

    /// A refresh token refused after a soft rejection of the same generation ends the session softly without a
    /// confirmation: tuwunel answers an expired token softly once and then forgets it, so a `whoami` would be answered
    /// hard for a device that still exists.
    @Test func aRefusalAfterASoftRejectionEndsTheSessionSoftlyWithoutAWhoami() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, .failure(.authentication(.refreshRejected)))

        // Act
        let outcome = await fixture.refresher.refresh(after: .initial, reported: .soft)
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(outcome == .ended(.softLoggedOut(.refreshTokenExpired)))
        #expect(stage == .softLoggedOut(.refreshTokenExpired))
        #expect(fixture.sender.requests(.refresh).count == 1)
        #expect(fixture.sender.requests(.getTokenOwner).isEmpty)
    }

    /// A server that refuses the refresh token but accepts the access token: the refresh token is final and forgotten in
    /// the store, nothing ends while the access token works and the account stays `active`; the next soft rejection ends
    /// the session softly without another refresh request or `whoami`, as `refreshTokenExpired`: the server stopped
    /// renewing the session, which is what the sign-in has to say.
    @Test func aRefusedRefreshWhoseAccessTokenWhoamiAcceptsIsNeverSentAgain() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, .failure(.rejected(.unknownToken(.hard), status: 401)))
        fixture.sender.script(.getTokenOwner, .value(GetTokenOwnerResponse(userId: try UserId("@alice:example.org"))))

        // Act
        let outcome = await fixture.refresher.refresh(after: .initial)
        let stage = try await fixture.stage()
        let row = try await fixture.row()
        let next = await fixture.refresher.refresh(after: .initial, reported: .soft)
        await fixture.writer.release()

        // Assert
        #expect(outcome == .retryLater(.rejected(.unknownToken(.hard), status: 401)))
        #expect(stage == .active)
        #expect(row.refresh == .notIssued)
        #expect(next == .ended(.softLoggedOut(.refreshTokenExpired)))
        #expect(fixture.sender.requests(.refresh).count == 1)
        #expect(fixture.sender.requests(.getTokenOwner).count == 1)
    }

    /// The next owner after a refresh was cut off replays the same refresh token as its first request, before anything
    /// else (attack R1-P12), and commits generation 1.
    @Test func theNextOwnerReplaysAnInFlightRefreshBeforeAnyOtherRequest() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make(state: .inFlight)
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))
        let next = try await fixture.nextOwner()

        // Act
        let preparation = await next.refresher.prepareForRequests()
        let generation = await next.refresher.generation
        await next.writer.release()

        // Assert
        #expect(preparation == .attempted(.refreshed(try CredentialGeneration(1))))
        #expect(generation == (try CredentialGeneration(1)))
        #expect(fixture.sender.requests.map(\.operation) == [.refresh])
        #expect(fixture.sender.requests(.refresh).first?.text == #"{"refresh_token":"refresh-0"}"#)
    }

    /// A token the estimate shows past its whole lifetime is refreshed before the first request; one that is not even
    /// due is left alone and sends nothing (attack R1-B11). The estimate moves only with the manual clock.
    @Test func aTokenTheEstimateShowsExpiredIsRefreshedBeforeTheFirstRequestAndANotYetDueOneIsNot() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))
        fixture.estimate.observe(.known(ServerInstant(milliseconds: 1_010_000)))
        let early = await fixture.refresher.prepareForRequests()
        let sentEarly = fixture.sender.requests(.refresh).count
        await fixture.time.advance(by: .seconds(200))

        // Act
        let late = await fixture.refresher.prepareForRequests()
        await fixture.writer.release()

        // Assert
        #expect(early == .unchanged)
        #expect(sentEarly == 0)
        #expect(late == .attempted(.refreshed(try CredentialGeneration(1))))
        #expect(fixture.sender.requests(.refresh).count == 1)
    }

    /// A soft-logged-out account's next owner starts ended and never replays the refused refresh token.
    @Test func aSoftLoggedOutAccountsNextOwnerStartsEndedAndNeverReplaysTheRefusedToken() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, .failure(.rejected(.unknownToken(.soft), status: 401)))
        let first = await fixture.refresher.refresh(after: .initial)
        let next = try await fixture.nextOwner()

        // Act
        let preparation = await next.refresher.prepareForRequests()
        await next.writer.release()

        // Assert
        #expect(first == .ended(.softLoggedOut(.refreshTokenExpired)))
        #expect(preparation == .attempted(.ended(.softLoggedOut(.refreshTokenExpired))))
        #expect(fixture.sender.requests(.refresh).count == 1)
    }

    /// An OAuth session refreshes at the token endpoint persisted with it, with the refresh grant, so no metadata fetch
    /// is needed offline (C58); an answer without a new refresh token keeps the old one.
    @Test func anOAuthSessionRefreshesAtItsPersistedTokenEndpointAndKeepsTheOldRefreshToken() async throws {
        // Arrange
        let endpoint = try EndpointURL("https://auth.example.org/token")
        let session = OAuthSession(issuer: "https://auth.example.org/", clientId: "client-1", tokenEndpoint: endpoint, revocationEndpoint: nil)
        let fixture = try await RefresherFixture.make(api: .oauth(session))
        fixture.sender.script(
            .oauthToken,
            .value(
                OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer", expiresIn: 300),
                date: .known(ServerInstant(milliseconds: 2_000_000))))

        // Act
        let outcome = await fixture.refresher.refresh(after: .initial)
        let row = try await fixture.row()
        await fixture.writer.release()

        // Assert
        #expect(outcome == .refreshed(try CredentialGeneration(1)))
        #expect(fixture.sender.requests.map(\.operation) == [.oauthToken])
        #expect(fixture.sender.requests(.oauthToken).first?.text == "grant_type=refresh_token&refresh_token=refresh-0&client_id=client-1")
        #expect(row.api == .oauth(session))
        #expect(row.access == AccessToken("access-1"))
        #expect(row.refresh == .issued(RefreshToken("refresh-0")))
        #expect(
            row.schedule
                == .scheduled(
                    RefreshSchedule(dueAt: ServerInstant(milliseconds: 2_150_000), expiresAt: ServerInstant(milliseconds: 2_300_000))))
    }
}

/// A `guest_upgrade` row the store cannot decode (step `requested` naming a device), so every read of the journal fails.
private enum UndecodableUpgradeRow: StoreStatement {
    /// The one statement.
    case write

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO guest_upgrade (id, step, device_id) VALUES (1, 1, 'OTHERDEVICE')" }

    /// `account`.
    var module: SchemaModuleID { .account }
}
