import FabricAPI
import FabricAccount
import FabricCore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// A pair whose answer stated a lifetime but no readable `Date` (EI 1.10): the row holds no schedule on the homeserver's
/// clock, and the process that received the pair counts its lifetime from the answer's arrival on its continuous clock,
/// which counts sleep; a process that did not receive it refreshes it once, at its first quiet moment. Every reading is
/// on the fixture's manual clock.
@Suite(.scratchDirectory)
struct UndatedRefreshTests {
    /// A pair received here 120 s long is not due for 60 s, due from 60 s, expired from 120 s, and its row holds no
    /// schedule throughout.
    @Test func aPairReceivedWithoutADateIsDueAtHalfItsLifetimeAndExpiredAtTheWholeOnTheContinuousClock() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make(pair: .undatedReceivedHere)

        // Act
        let atArrival = await fixture.refresher.phase()
        await fixture.time.advance(by: .seconds(59))
        let beforeHalf = await fixture.refresher.phase()
        await fixture.time.advance(by: .seconds(1))
        let atHalf = await fixture.refresher.phase()
        await fixture.time.advance(by: .seconds(60))
        let atWhole = await fixture.refresher.phase()
        let row = try await fixture.row()

        // Assert
        #expect(atArrival == .notYetDue(remaining: .seconds(60)))
        #expect(beforeHalf == .notYetDue(remaining: .seconds(1)))
        #expect(atHalf == .due)
        #expect(atWhole == .expired)
        #expect(row.schedule == .reactiveOnly)
    }

    /// The Mac sleeps 130 s after the pair arrived: the continuous clock counts the sleep, so the pair is expired at the
    /// wake, and the owner refreshes it before its first request.
    @Test func aPairWhoseLifetimeEndedAsleepIsRefreshedBeforeTheFirstRequestAfterTheWake() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make(pair: .undatedReceivedHere)
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))

        // Act
        await fixture.time.sleepMachine(for: .seconds(130))
        let atWake = await fixture.refresher.phase()
        let prepared = await fixture.refresher.prepareForRequests()

        // Assert
        #expect(atWake == .expired)
        #expect(prepared == .attempted(.refreshed(try CredentialGeneration(1))))
    }

    /// A pair this process did not receive is due at once, so the timer refreshes it at its first quiet moment; a second
    /// owner (another process) of a pair the first one received is in the same place.
    @Test func aPairThisProcessDidNotReceiveIsDueAtOnce() async throws {
        // Arrange
        let elsewhere = try await RefresherFixture.make(pair: .undatedElsewhere)
        let received = try await RefresherFixture.make(pair: .undatedReceivedHere)

        // Act
        let phase = await elsewhere.refresher.phase()
        let next = try await received.nextOwner()
        let phaseOfTheNextOwner = await next.refresher.phase()

        // Assert
        #expect(phase == .due)
        #expect(phaseOfTheNextOwner == .due)
    }

    /// The refresh of a pair from elsewhere commits an undated pair this process received, so the new pair is due at
    /// half its own lifetime from its answer's arrival, and its row still holds no schedule.
    @Test func theRefreshedPairIsCountedFromItsOwnArrival() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make(pair: .undatedElsewhere)
        fixture.sender.script(
            .refresh,
            .value(
                RefreshResponse(accessToken: AccessToken("access-1"), refreshToken: RefreshToken("refresh-1"), expiresInMs: 40_000),
                date: .unknown(.notReportedByServer)))
        await fixture.time.advance(by: .seconds(5))

        // Act
        let attempt = await fixture.refresher.refreshIfDue()
        let afterTheRefresh = await fixture.refresher.phase()
        await fixture.time.advance(by: .seconds(20))
        let atItsHalf = await fixture.refresher.phase()
        let row = try await fixture.row()

        // Assert
        #expect(attempt == .attempted(.refreshed(try CredentialGeneration(1))))
        #expect(afterTheRefresh == .notYetDue(remaining: .seconds(20)))
        #expect(atItsHalf == .due)
        #expect(row.schedule == .reactiveOnly)
    }

    /// A pair with a schedule on the homeserver's clock is due at once while this process has read no `Date` (a relaunch
    /// against a server that sends none), and on the clock once one was read.
    @Test func aScheduledPairIsDueOnceWhileNoServerClockCanBeRead() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()

        // Act
        let unread = await fixture.refresher.phase()
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        let read = await fixture.refresher.phase()

        // Assert
        #expect(unread == .due)
        #expect(read == .notYetDue(remaining: .seconds(60)))
    }

    /// A pair whose answer stated no lifetime is never due, however long after its arrival.
    @Test func aPairWithoutALifetimeIsNeverDue() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make(pair: .undatedWithoutLifetime)

        // Act
        await fixture.time.advance(by: .seconds(86_400))
        let phase = await fixture.refresher.phase()
        let attempt = await fixture.refresher.refreshIfDue()

        // Assert
        #expect(phase == .unscheduled)
        #expect(attempt == .notDue)
    }
}
