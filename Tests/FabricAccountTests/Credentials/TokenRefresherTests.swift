import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

/// The owner's `TokenRefresher` over a real account store and a scripted coordinator (EI 1.10; C57, C58,
/// attacks R1-B11, R1-P12). Weaker oracle: the server answers are scripted from the specification and tuwunel's
/// documented behaviour; the integration suite checks the same sequences against tuwunel itself.
@Suite(.scratchDirectory)
struct TokenRefresherTests {
    /// Five rejections of one generation arriving while the refresh is on the wire join it: one request, one
    /// commit of generation 1 with both new tokens, the new schedule and `refresh_state` idle.
    @Test(.timeLimit(.minutes(1))) func concurrentRejectionsOfOneGenerationSendOneRefresh() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        let gate = Gate()
        fixture.sender.script(.refresh, .held(gate, RefresherFixture.refreshed("access-1", "refresh-1")))
        let refresher = fixture.refresher

        // Act
        let outcomes = await withTaskGroup(of: RefreshOutcome.self) { group -> [RefreshOutcome] in
            for _ in 0..<5 {
                group.addTask { await refresher.refresh(after: .initial) }
            }
            await gate.waitForArrivals(1)
            gate.open()
            return await group.reduce(into: []) { $0.append($1) }
        }
        let row = try await fixture.row()
        await fixture.writer.release()

        // Assert
        let next = try CredentialGeneration(1)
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
    @Test func rejectionOfAReplacedGenerationSendsNothing() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))
        _ = await fixture.refresher.refresh(after: .initial)

        // Act
        let outcome = await fixture.refresher.refresh(after: .initial)
        await fixture.writer.release()

        // Assert
        #expect(outcome == .refreshed(try CredentialGeneration(1)))
        #expect(fixture.sender.requests(.refresh).count == 1)
    }

    /// 503, a refused connection and an HTML 502 never end the session: each is `retryLater` with its failure,
    /// the registry stays `active`, the tokens stay, and the refresh stays marked in flight for a replay (C58).
    @Test func transientFailuresKeepTheSessionAndTheInFlightMark() async throws {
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
        }
        let row = try await fixture.row()
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(outcomes == failures.map(RefreshOutcome.retryLater))
        #expect(stage == .active)
        #expect(row.generation == .initial)
        #expect(row.access == AccessToken("access-0"))
        #expect(row.refresh == .issued(RefreshToken("refresh-0")))
        #expect(row.refreshState == .inFlight)
    }

    /// An answer lost after sending is resent at once with the same refresh token, and the second answer is
    /// committed.
    @Test func lostAnswerIsResentWithTheSameRefreshToken() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, .failure(.outcomeUnknown(.timedOutAfterSend)))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))

        // Act
        let outcome = await fixture.refresher.refresh(after: .initial)
        await fixture.writer.release()

        // Assert
        #expect(outcome == .refreshed(try CredentialGeneration(1)))
        #expect(fixture.sender.requests(.refresh).map(\.text) == Array(repeating: #"{"refresh_token":"refresh-0"}"#, count: 2))
    }

    /// `M_UNKNOWN_TOKEN` with `soft_logout: true` on the refresh soft-logs the account out and keeps every token
    /// (C58, A5).
    @Test func softUnknownTokenOnTheRefreshSoftLogsOutAndKeepsTheTokens() async throws {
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

    /// A refused refresh token is confirmed with `whoami` on the current access token: a hard rejection there
    /// retires the store as revoked; the confirmation carries the stored token, outside the credential store.
    @Test func refusedRefreshConfirmedByWhoamiRetiresTheStore() async throws {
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
        let confirmation = fixture.sender.requests(.getTokenOwner).first
        guard case .provisional(let credential) = confirmation?.scope else {
            Issue.record("expected the confirmation to carry the stored token, got \(String(describing: confirmation?.scope))")
            return
        }
        #expect(credential.token == AccessToken("access-0"))
    }

    /// A refresh token refused after a soft rejection of the same generation ends the session softly without a
    /// confirmation: tuwunel answers an expired token softly once and then forgets it, so a `whoami` would be
    /// answered hard for a device that still exists.
    @Test func refusalAfterASoftRejectionSoftLogsOutWithoutConfirmation() async throws {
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
        #expect(fixture.sender.requests(.getTokenOwner).isEmpty)
    }

    /// A server that refuses the refresh token but accepts the access token contradicted itself: transient,
    /// nothing ends.
    @Test func refusedRefreshWithAnAcceptedAccessTokenIsTransient() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, .failure(.rejected(.unknownToken(.hard), status: 401)))
        fixture.sender.script(.getTokenOwner, .value(GetTokenOwnerResponse(userId: try UserId("@alice:example.org"))))

        // Act
        let outcome = await fixture.refresher.refresh(after: .initial)
        let stage = try await fixture.stage()
        await fixture.writer.release()

        // Assert
        #expect(outcome == .retryLater(.serverUnavailable(status: 200)))
        #expect(stage == .active)
    }

    /// The next owner after a refresh was cut off replays the same refresh token as its first request, before
    /// anything else (attack R1-P12).
    @Test func nextOwnerReplaysAnInFlightRefreshFirst() async throws {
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

    /// A token the estimate shows past its whole lifetime is refreshed before the first request; one that is
    /// not even due is left alone (attack R1-B11).
    @Test func knownExpiredTokenIsRefreshedBeforeTheFirstRequest() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))
        fixture.estimate.observe(.known(ServerInstant(milliseconds: 1_010_000)))
        let early = await fixture.refresher.prepareForRequests()
        fixture.clock.advance(by: .seconds(200))

        // Act
        let late = await fixture.refresher.prepareForRequests()
        await fixture.writer.release()

        // Assert
        #expect(early == .unchanged)
        #expect(late == .attempted(.refreshed(try CredentialGeneration(1))))
        #expect(fixture.sender.requests(.refresh).count == 1)
    }

    /// A yield waits at most its limit for a refresh on the wire, then abandons it: the in-flight mark stays for
    /// the next owner and every later call answers that ownership was lost.
    @Test(.timeLimit(.minutes(1))) func yieldAbandonsARefreshThatOutlastsTheLimit() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        let gate = Gate()
        fixture.sender.script(.refresh, .held(gate, RefresherFixture.refreshed("access-1", "refresh-1")))
        let refresher = fixture.refresher

        // Act
        let finish = await withTaskGroup(of: InFlightFinish?.self) { group -> InFlightFinish? in
            group.addTask {
                _ = await refresher.refresh(after: .initial)
                return nil
            }
            await gate.waitForArrivals(1)
            group.addTask { await refresher.finishInFlight(within: .seconds(5)) }
            await fixture.clock.waitForSleepers(atLeast: 1)
            fixture.clock.advance(by: .seconds(5))
            let finish = await group.reduce(into: [InFlightFinish]()) { found, next in next.map { found.append($0) } }.first
            gate.open()
            return finish
        }
        let later = await refresher.refresh(after: .initial)
        let row = try await fixture.row()
        await fixture.writer.release()

        // Assert
        #expect(finish == .abandoned)
        #expect(later == .ownershipLost)
        #expect(row.refreshState == .inFlight)
        #expect(row.generation == .initial)
    }

    /// A soft-logged-out account's next owner starts ended and never replays the refused refresh token.
    @Test func softLoggedOutAccountsNextOwnerSendsNothing() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, .failure(.rejected(.unknownToken(.soft), status: 401)))
        _ = await fixture.refresher.refresh(after: .initial)
        let next = try await fixture.nextOwner()

        // Act
        let preparation = await next.refresher.prepareForRequests()
        await next.writer.release()

        // Assert
        #expect(preparation == .attempted(.ended(.softLoggedOut(.refreshTokenExpired))))
        #expect(fixture.sender.requests(.refresh).count == 1)
    }

    /// An OAuth session refreshes at the token endpoint persisted with it, with the refresh grant, so no metadata
    /// fetch is needed offline (C58); an answer without a new refresh token keeps the old one.
    @Test func oauthSessionRefreshesAtItsPersistedTokenEndpoint() async throws {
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
