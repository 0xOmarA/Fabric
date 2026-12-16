import FabricAccount
import FabricCore
import FabricTestTime
import Testing

/// The persisted refresh schedule and the homeserver-clock estimate (EI 1.10; Law 14, auth report A6). Weaker
/// oracle: the arithmetic of EI 1.10 step 3 written as expectations; the schedule against tuwunel's own token
/// lifetimes is covered by the integration suite.
struct TokenScheduleTests {
    /// A lifetime and a `Date` give a refresh due at half the lifetime and an expiry at its end, on the server's
    /// clock.
    @Test func scheduleIsHalfTheLifetimeFromTheServerDate() {
        let issued = ServerInstant(milliseconds: 1_700_000_000_000)

        let schedule = TokenSchedule(lifetime: .limited(.seconds(120)), issuedAt: .known(issued))

        #expect(
            schedule
                == .scheduled(
                    RefreshSchedule(
                        dueAt: ServerInstant(milliseconds: 1_700_000_060_000), expiresAt: ServerInstant(milliseconds: 1_700_000_120_000))))
    }

    /// No lifetime, or no known issue instant, means the token is refreshed only at its first rejection.
    @Test func missingLifetimeOrIssueInstantIsReactiveOnly() {
        let issued = ServerInstant(milliseconds: 1_700_000_000_000)

        let unstated = TokenSchedule(lifetime: .unstated, issuedAt: .known(issued))
        let undated = TokenSchedule(lifetime: .limited(.seconds(120)), issuedAt: .unknown(.notReportedByServer))

        #expect(unstated == .reactiveOnly)
        #expect(undated == .reactiveOnly)
    }

    /// The phase moves from not yet due (with the remaining time), to due at half the lifetime, to expired.
    @Test func phaseIsNotYetDueThenDueThenExpired() {
        let schedule = RefreshSchedule(dueAt: ServerInstant(milliseconds: 60_000), expiresAt: ServerInstant(milliseconds: 120_000))

        let early = schedule.phase(at: ServerInstant(milliseconds: 45_000))
        let due = schedule.phase(at: ServerInstant(milliseconds: 60_000))
        let expired = schedule.phase(at: ServerInstant(milliseconds: 120_000))

        #expect(early == .notYetDue(remaining: .seconds(15)))
        #expect(due == .due)
        #expect(expired == .expired)
    }

    /// Zero, negative and missing `expires_in_ms` state no lifetime; `expires_in` is in seconds.
    @Test func wireLifetimesBelowOneStateNoLifetime() {
        let values: [Int64?] = [nil, 0, -5, 3_000]

        let milliseconds = values.map(TokenLifetime.init(milliseconds:))
        let seconds = TokenLifetime(seconds: 300)

        #expect(milliseconds == [.unstated, .unstated, .unstated, .limited(.seconds(3))])
        #expect(seconds == .limited(.seconds(300)))
    }

    /// The estimate is unknown before any `Date`, then the newest `Date` plus the continuous time since.
    @Test func estimateIsNewestDatePlusContinuousTimeSince() async {
        let time = ManualTimeSource()
        let estimate = ServerClockEstimate(time: time.timeSource)
        let before = estimate.now

        estimate.observe(.known(ServerInstant(milliseconds: 1_000_000)))
        await time.advance(by: .seconds(30))
        let after = estimate.now

        #expect(before == .unknown(.notYetLoaded))
        #expect(after == .known(ServerInstant(milliseconds: 1_030_000)))
    }

    /// A delayed answer whose `Date` is older than the current estimate never moves it backwards.
    @Test func olderDateNeverMovesTheEstimateBack() async {
        let time = ManualTimeSource()
        let estimate = ServerClockEstimate(time: time.timeSource)
        estimate.observe(.known(ServerInstant(milliseconds: 1_000_000)))
        await time.advance(by: .seconds(10))

        estimate.observe(.known(ServerInstant(milliseconds: 1_005_000)))
        let now = estimate.now

        #expect(now == .known(ServerInstant(milliseconds: 1_010_000)))
    }
}
