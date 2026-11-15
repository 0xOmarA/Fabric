import FabricAPI
import FabricAccount
import FabricCore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// When a refresh goes out and what it is scheduled on (EI 1.10): a refresh that failed transiently is not asked again
/// before a growing pace, whatever triggers it; a token past its lifetime is refreshed before a request carries it, once
/// for every request that reads it; a refreshed token is scheduled on the account's own clock, so a server whose clock
/// was set back cannot make every new token due the moment it is stored.
@Suite(.scratchDirectory)
struct RefreshPaceTests {
    /// A refresh answered 503 is not sent again for 2 s, then 4 s after the second 503, whichever trigger asks (a
    /// rejection, the timer's due refresh); the stored token stays meanwhile. The third attempt succeeds and clears the
    /// pace.
    @Test func aRefreshThatFailedTransientlyWaitsAGrowingPaceBeforeItIsSentAgain() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        fixture.sender.script(.refresh, .failure(.serverUnavailable(status: 503)), times: 2)
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))
        let refresher = fixture.refresher
        await fixture.time.advance(by: .seconds(61))

        // Act
        let first = await refresher.refresh(after: .initial)
        let pacedRejection = await refresher.refresh(after: .initial)
        let pacedTimer = await refresher.refreshIfDue()
        await fixture.time.advance(by: .milliseconds(1_999))
        let stillPaced = await refresher.refreshIfDue()
        let sentWithinTheFirstPace = fixture.sender.requests(.refresh).count
        await fixture.time.advance(by: .milliseconds(1))
        let second = await refresher.refreshIfDue()
        await fixture.time.advance(by: .milliseconds(3_999))
        let pacedAgain = await refresher.refresh(after: .initial)
        let sentWithinTheSecondPace = fixture.sender.requests(.refresh).count
        await fixture.time.advance(by: .milliseconds(1))
        let third = await refresher.refresh(after: .initial)
        let row = try await fixture.row()

        // Assert
        let unavailable = RefreshOutcome.retryLater(.serverUnavailable(status: 503))
        #expect(first == unavailable)
        #expect(pacedRejection == unavailable)
        #expect(pacedTimer == .attempted(unavailable))
        #expect(stillPaced == .attempted(unavailable))
        #expect(sentWithinTheFirstPace == 1)
        #expect(second == .attempted(unavailable))
        #expect(pacedAgain == unavailable)
        #expect(sentWithinTheSecondPace == 2)
        #expect(third == .refreshed(try CredentialGeneration(1)))
        #expect(fixture.sender.requests(.refresh).count == 3)
        #expect(row.generation == (try CredentialGeneration(1)))
        #expect(try await fixture.stage() == .active)
    }

    /// A refresh answered 429 with `Retry-After: 30 s` is not sent again for 30 s.
    @Test func aRateLimitedRefreshIsNotSentAgainBeforeItsRetryAfter() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, .failure(.rateLimited(retryAfter: .seconds(30))))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))
        let refresher = fixture.refresher

        // Act
        let limited = await refresher.refresh(after: .initial)
        await fixture.time.advance(by: .milliseconds(29_999))
        let paced = await refresher.refresh(after: .initial)
        let sentWithinRetryAfter = fixture.sender.requests(.refresh).count
        await fixture.time.advance(by: .milliseconds(1))
        let refreshed = await refresher.refresh(after: .initial)

        // Assert
        #expect(limited == .retryLater(.rateLimited(retryAfter: .seconds(30))))
        #expect(paced == limited)
        #expect(sentWithinRetryAfter == 1)
        #expect(refreshed == .refreshed(try CredentialGeneration(1)))
    }

    /// A token the account's clock shows past its 120 s lifetime is refreshed before a request carries it: five readers
    /// at once get one refresh. A token not past it, or a generation no longer stored, is usable with no request.
    @Test func aTokenPastItsLifetimeIsRefreshedOnceBeforeAnyRequestCarriesIt() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1", date: ServerInstant(milliseconds: 1_200_000)))
        let refresher = fixture.refresher
        let beforeExpiry = await refresher.refreshIfExpired(.initial)
        await fixture.time.sleepMachine(for: .seconds(200))

        // Act
        let checks = await withTaskGroup(of: ExpiryCheck.self) { group -> [ExpiryCheck] in
            for _ in 0..<5 {
                group.addTask { await refresher.refreshIfExpired(.initial) }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        let stale = await refresher.refreshIfExpired(.initial)
        let fresh = await refresher.refreshIfExpired(try CredentialGeneration(1))

        // Assert
        #expect(beforeExpiry == .usable)
        #expect(checks == Array(repeating: .attempted(.refreshed(try CredentialGeneration(1))), count: 5))
        #expect(stale == .usable)
        #expect(fresh == .usable)
        #expect(fixture.sender.requests(.refresh).count == 1)
    }

    /// The server's clock is set back an hour between two answers: the refresh answer's `Date` is an hour behind the
    /// account's clock, which never goes back. The new token is due 60 s after its answer arrived on that clock, not at
    /// once: the timer has nothing to do for 60 s.
    @Test func aTokenIssuedByAServerWhoseClockWasSetBackIsDueHalfItsLifetimeAfterItArrived() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        await fixture.time.advance(by: .seconds(61))
        let setBack = RefresherFixture.issuedAt.advanced(by: .seconds(61 - 3_600))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1", date: setBack))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-2", "refresh-2", date: setBack))

        // Act
        let first = await fixture.refresher.refreshIfDue()
        let phase = await fixture.refresher.phase()
        let again = await fixture.refresher.refreshIfDue()

        // Assert
        #expect(first == .attempted(.refreshed(try CredentialGeneration(1))))
        #expect(phase == .notYetDue(remaining: .seconds(60)))
        #expect(again == .notDue)
        #expect(fixture.sender.requests(.refresh).count == 1)
    }
}
