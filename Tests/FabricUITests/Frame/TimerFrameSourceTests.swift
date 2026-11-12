import FabricPresentation
import FabricTestTime
import FabricUI
import Testing

/// The timer frame source of a suite bundle (`FABRIC_SUITE_FRAMES=timer`): one refresh per period while resumed, none
/// while paused or never resumed, and under the scheduler an idle window stops it.
@MainActor
@Suite
struct TimerFrameSourceTests {
    /// A client counting the frames it ran in.
    final class CountingClient: FrameClient {
        /// The frames it ran in.
        private(set) var ticks: [FrameTick] = []

        /// A client.
        init() {}

        /// Records the frame.
        func frame(_ tick: FrameTick) {
            ticks.append(tick)
        }
    }

    /// Resumed, the source calls its handler once per period and not before; paused, it stops and leaves nothing
    /// waiting on the clock.
    @Test func refreshesOncePerPeriodOnlyWhileResumed() async {
        // Arrange
        let time = ManualTimeSource()
        let source = TimerFrameSource(time: time.timeSource, period: .milliseconds(10))
        var refreshes = 0
        source.connect { refreshes += 1 }

        // Act
        source.resume()
        await time.continuous.sleepers(atLeast: 1)
        await time.advance(by: .milliseconds(9))
        let beforeAPeriod = refreshes
        await time.advance(by: .milliseconds(1))
        let afterOnePeriod = refreshes
        await time.advance(by: .milliseconds(30))
        let afterFourPeriods = refreshes
        source.pause()
        await time.settle()
        await time.advance(by: .milliseconds(100))

        // Assert
        #expect(beforeAPeriod == 0)
        #expect(afterOnePeriod == 1)
        #expect(afterFourPeriods == 4)
        #expect(refreshes == 4)
        #expect(source.isTicking == false)
        #expect(time.sleeperCount == 0)
    }

    /// A source never resumed never refreshes and never waits on the clock.
    @Test func neverResumedNeverRefreshes() async {
        // Arrange
        let time = ManualTimeSource()
        let source = TimerFrameSource(time: time.timeSource, period: .milliseconds(10))
        var refreshes = 0
        source.connect { refreshes += 1 }

        // Act
        await time.advance(by: .seconds(1))

        // Assert
        #expect(refreshes == 0)
        #expect(source.isTicking == false)
        #expect(time.sleeperCount == 0)
    }

    /// Under the scheduler, a request runs its client at the next tick and the scheduler then pauses the timer, so
    /// an idle window does no work; a later request resumes it.
    @Test func schedulerPausesTheTimerWhenNothingWaits() async {
        // Arrange
        let time = ManualTimeSource()
        let source = TimerFrameSource(time: time.timeSource, period: .milliseconds(10))
        let scheduler = FrameScheduler(source: source)
        let client = CountingClient()

        // Act
        scheduler.requestFrame(for: client)
        await time.continuous.sleepers(atLeast: 1)
        await time.advance(by: .milliseconds(10))
        let tickingAfterFrame = source.isTicking
        await time.advance(by: .milliseconds(100))
        let ticksWhileIdle = client.ticks
        scheduler.requestFrame(for: client)
        await time.continuous.sleepers(atLeast: 1)
        await time.advance(by: .milliseconds(10))

        // Assert
        #expect(tickingAfterFrame == false)
        #expect(ticksWhileIdle == [FrameTick(number: 1)])
        #expect(client.ticks == [FrameTick(number: 1), FrameTick(number: 2)])
        #expect(scheduler.state == .paused)
        #expect(scheduler.statistics.resumes == 2)
        #expect(scheduler.statistics.pauses == 2)
        #expect(time.sleeperCount == 0)
    }
}
