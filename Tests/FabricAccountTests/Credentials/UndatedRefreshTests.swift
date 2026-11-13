import FabricAPI
import FabricAccount
import FabricCore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// Tokens issued in answers without a readable `Date` (EI 1.10): the account's clock reads the Mac's as a stand-in once
/// such an answer came and no `Date` ever did (`ServerClockEstimate`), so a token is scheduled as issued when its answer
/// arrived, and a pair whose schedule no clock can read is refreshed once at the first quiet moment. Every reading is on
/// the fixture's manual clock, whose Mac clock starts at `MacClock.reference`.
@Suite(.scratchDirectory)
struct UndatedRefreshTests {
    /// A refresh answered without a `Date` stores the new pair with a schedule counted from the Mac's time when the answer
    /// arrived: due at half its 40 s lifetime, expired at the whole.
    @Test func aPairIssuedWithoutADateIsScheduledFromTheMacsTimeAtItsArrival() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(
            .refresh,
            .value(
                RefreshResponse(accessToken: AccessToken("access-1"), refreshToken: RefreshToken("refresh-1"), expiresInMs: 40_000),
                date: .unknown(.notReportedByServer)))
        await fixture.time.advance(by: .seconds(5))
        let arrived = fixture.time.mac.now()

        // Act
        let outcome = await fixture.refresher.refresh(after: .initial)
        let row = try await fixture.row()
        let afterTheRefresh = await fixture.refresher.phase()
        await fixture.time.advance(by: .seconds(20))
        let atHalf = await fixture.refresher.phase()
        await fixture.time.advance(by: .seconds(20))
        let atWhole = await fixture.refresher.phase()

        // Assert
        #expect(outcome == .refreshed(try CredentialGeneration(1)))
        #expect(row.schedule == .scheduled(RefreshSchedule(dueAt: arrived.advanced(by: .seconds(20)), expiresAt: arrived.advanced(by: .seconds(40)))))
        #expect(afterTheRefresh == .notYetDue(remaining: .seconds(20)))
        #expect(atHalf == .due)
        #expect(atWhole == .expired)
    }

    /// A pair with a schedule on the homeserver's clock is due at once while this process's clock tells no time at all,
    /// and on the clock once it does.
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
}
