import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The proactive refresh timer over the real `TokenRefresher` on `RefresherFixture` (EI 1.10; backbone 3.7): the
/// token becomes due through the homeserver-clock estimate as the manual clock moves, the refresh goes out through the
/// scripted coordinator and commits the next generation, and the new pair's schedule is announced. Every read follows
/// a `settle()` or an `advance`, which return once the timer and the refresher are parked again, so "nothing was sent"
/// is an exact zero; the announcement is read by a tracked reader that is cancelled once the timer ended, so a missing
/// one reads `nil` rather than waiting forever.
@Suite(.scratchDirectory)
struct ProactiveRefreshOverRefresherTests {
    /// 61 s after the estimate saw the issue instant the 120 s token is past its due instant, yet nothing is sent until
    /// the lease's first segment commits and 5 s pass after a path change; then one refresh commits generation 1 and
    /// the new pair's schedule (due at half its lifetime from the answer's `Date`) is announced.
    @Test func aStoredTokenDueOnTheEstimateIsRefreshedOnceAfterTheFirstSegmentAndAQuietPathAndItsNewScheduleAnnounced()
        async throws
    {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        let timer = ProactiveRefreshTimer(refresher: fixture.refresher, time: fixture.time.timeSource)
        let schedules = fixture.refresher.scheduleChanges()
        let moments = TrackedStream<RefreshMoment>.makeStream()
        let run = fixture.time.activity.root("test.timer") { await timer.run(moments.stream) }
        let announced = fixture.time.activity.root("test.schedules") { () -> TokenSchedule? in
            var iterator = schedules.makeAsyncIterator()
            return await iterator.next()
        }
        await fixture.time.settle()

        // Act
        await fixture.time.advance(by: .seconds(61))
        let beforeSegment = fixture.sender.requests(.refresh).count
        moments.continuation.yield(.pathChanged)
        moments.continuation.yield(.firstSegmentCommitted)
        await fixture.time.settle()
        let withinQuietTime = fixture.sender.requests(.refresh).count
        await fixture.time.advance(by: ProactiveRefreshTimer.pathQuietTime)
        let afterQuietTime = fixture.sender.requests(.refresh).count
        moments.continuation.finish()
        await run.value
        announced.cancel()
        let schedule = await announced.value
        let generation = await fixture.refresher.generation
        let row = try await fixture.row()
        await fixture.writer.release()

        // Assert
        #expect(beforeSegment == 0)
        #expect(withinQuietTime == 0)
        #expect(afterQuietTime == 1)
        #expect(generation == (try CredentialGeneration(1)))
        #expect(row.generation == (try CredentialGeneration(1)))
        #expect(
            schedule
                == .scheduled(
                    RefreshSchedule(dueAt: ServerInstant(milliseconds: 1_160_000), expiresAt: ServerInstant(milliseconds: 1_220_000))))
    }

    /// A stored token that came due on the estimate while the Mac was going to sleep is not refreshed after a segment
    /// that committed before the sleep, nor after the wake alone; the first segment after the wake sends exactly one
    /// refresh.
    @Test func aStoredTokenDueOnTheEstimateIsNotRefreshedWhileAsleepNorAfterTheWakeUntilItsFirstSegment() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-1", "refresh-1"))
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        let timer = ProactiveRefreshTimer(refresher: fixture.refresher, time: fixture.time.timeSource)
        let moments = TrackedStream<RefreshMoment>.makeStream()
        let run = fixture.time.activity.root("test.timer") { await timer.run(moments.stream) }
        await fixture.time.settle()

        // Act
        moments.continuation.yield(.firstSegmentCommitted)
        moments.continuation.yield(.willSleep)
        await fixture.time.settle()
        await fixture.time.advance(by: .seconds(70))
        let asleep = fixture.sender.requests(.refresh).count
        moments.continuation.yield(.didWake)
        await fixture.time.settle()
        let wokenWithoutSegment = fixture.sender.requests(.refresh).count
        moments.continuation.yield(.firstSegmentCommitted)
        await fixture.time.settle()
        let afterSegment = fixture.sender.requests(.refresh).count
        moments.continuation.finish()
        await run.value
        let generation = await fixture.refresher.generation
        await fixture.writer.release()

        // Assert
        #expect([asleep, wokenWithoutSegment, afterSegment] == [0, 0, 1])
        #expect(generation == (try CredentialGeneration(1)))
    }
}
