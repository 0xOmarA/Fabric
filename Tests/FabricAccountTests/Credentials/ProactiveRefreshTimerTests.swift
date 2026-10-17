import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

/// The lease-scoped proactive refresh (EI 1.10; attacks R1-B11, R1-P12, R2-PERFORMANCE-06): at half the token's
/// lifetime on the homeserver-clock estimate, only at a quiet moment. Weaker oracle: the moments are fed by the
/// test; the integration suite checks the schedule against tuwunel's token lifetimes.
@Suite(.scratchDirectory)
struct ProactiveRefreshTimerTests {
    /// Past the due instant the timer still waits for the lease's first sync segment, then for 5 s after a path
    /// change, and only then refreshes, once.
    @Test(.timeLimit(.minutes(1))) func dueTokenWaitsForTheFirstSegmentAndAQuietPath() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        let gate = Gate()
        fixture.sender.script(.refresh, .held(gate, RefresherFixture.refreshed("access-1", "refresh-1")))
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        let timer = ProactiveRefreshTimer(refresher: fixture.refresher, time: fixture.clock.timeSource)
        let (moments, feed) = AsyncStream.makeStream(of: RefreshMoment.self)
        var schedules = fixture.refresher.scheduleChanges().makeAsyncIterator()

        // Act
        let observed = await withTaskGroup(of: Void.self) { group -> TimerObservation in
            group.addTask { await timer.run(moments) }
            await fixture.clock.waitForSleepers(atLeast: 1)
            fixture.clock.advance(by: .seconds(61))
            await settle()
            let beforeSegment = gate.arrivals
            feed.yield(.pathChanged)
            feed.yield(.firstSegmentCommitted)
            await Self.waitUntil(timer, noted: 2)
            await settle()
            let withinQuietTime = gate.arrivals
            await fixture.clock.waitForSleepers(atLeast: 1)
            fixture.clock.advance(by: .seconds(5))
            await gate.waitForArrivals(1)
            gate.open()
            let schedule = await schedules.next()
            feed.finish()
            await group.waitForAll()
            return TimerObservation(beforeSegment: beforeSegment, withinQuietTime: withinQuietTime, schedule: schedule)
        }
        let generation = await fixture.refresher.generation
        await fixture.writer.release()

        // Assert
        #expect(observed.beforeSegment == 0)
        #expect(observed.withinQuietTime == 0)
        #expect(fixture.sender.requests(.refresh).count == 1)
        #expect(generation == (try CredentialGeneration(1)))
        #expect(
            observed.schedule
                == .scheduled(
                    RefreshSchedule(dueAt: ServerInstant(milliseconds: 1_160_000), expiresAt: ServerInstant(milliseconds: 1_220_000))))
    }

    /// Between `willSleep` and the next wake a due token is never refreshed; after the wake the first segment
    /// must commit again before it is.
    @Test(.timeLimit(.minutes(1))) func sleepHoldsTheRefreshUntilAWakeAndItsFirstSegment() async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        let gate = Gate()
        fixture.sender.script(.refresh, .held(gate, RefresherFixture.refreshed("access-1", "refresh-1")))
        fixture.estimate.observe(.known(RefresherFixture.issuedAt))
        let timer = ProactiveRefreshTimer(refresher: fixture.refresher, time: fixture.clock.timeSource)
        let (moments, feed) = AsyncStream.makeStream(of: RefreshMoment.self)

        // Act
        let arrivals = await withTaskGroup(of: Void.self) { group -> [Int] in
            group.addTask { await timer.run(moments) }
            await fixture.clock.waitForSleepers(atLeast: 1)
            feed.yield(.firstSegmentCommitted)
            feed.yield(.willSleep)
            await Self.waitUntil(timer, noted: 2)
            fixture.clock.advance(by: .seconds(70))
            await settle()
            let asleep = gate.arrivals
            feed.yield(.didWake)
            await Self.waitUntil(timer, noted: 3)
            await settle()
            let wokenWithoutSegment = gate.arrivals
            feed.yield(.firstSegmentCommitted)
            await gate.waitForArrivals(1)
            let afterSegment = gate.arrivals
            gate.open()
            feed.finish()
            await group.waitForAll()
            return [asleep, wokenWithoutSegment, afterSegment]
        }
        await fixture.writer.release()

        // Assert
        #expect(arrivals == [0, 0, 1])
    }
}

extension ProactiveRefreshTimerTests {
    /// Returns once `timer` took `count` moments into account, however long a busy machine takes: giving up after
    /// a bounded number of turns would let a test move time before the moment applied. The timer offers only its
    /// count, so this re-reads it between scheduler turns; a timer that never notes the moment runs the test into
    /// its time limit.
    fileprivate static func waitUntil(_ timer: ProactiveRefreshTimer, noted count: Int) async {
        while await timer.momentsNoted < count {
            await Task.yield()
        }
    }
}

/// What the first timer test saw.
private struct TimerObservation: Sendable {
    /// Refresh requests before the first segment.
    let beforeSegment: Int
    /// Refresh requests within 5 s of the path change.
    let withinQuietTime: Int
    /// The schedule announced after the refresh.
    let schedule: TokenSchedule?
}
