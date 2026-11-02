import FabricAgentRole
import FabricCore
import FabricTestTime
import Synchronization
import Testing

/// The 5-second bound of the headless role's stop (backbone 3.3, PN 1.2.4): it counts on the role's clock from the
/// first stop request, `SIGTERM` or AppKit's termination request, and ends the process when the stop has not ended it
/// first; without a request it arms nothing.
@Suite
struct StopBoundTests {
    /// A stop request starts the bound: the process is still alive a nanosecond before 5 s of awake time and is ended
    /// exactly once at 5 s, and the lifecycle hears `terminate` as well.
    @Test func stopRequestEndsTheProcessAfterFiveSecondsOfAwakeTime() async {
        // Arrange
        let time = ManualTimeSource()
        let feed = AgentEventFeed()
        let exits = CountingExit()
        let bound = StopBound(time: time.timeSource, exit: exits)
        let running = time.activity.root("test.stopBound") { await bound.run(feed.stopRequests) }
        await time.settle()

        // Act
        feed.requestStop(.sigterm)
        await time.settle()
        await time.advance(by: StopBound.duration - .nanoseconds(1))
        let beforeBound = exits.count
        await time.advance(by: .nanoseconds(1))
        await running.value
        var events = feed.events.makeAsyncIterator()
        let heard = await events.next()

        // Assert
        #expect(beforeBound == 0)
        #expect(exits.count == 1)
        #expect(heard == .terminate)
        #expect(time.sleeperCount == 0)
    }

    /// Machine sleep does not count toward the bound: a stopped Mac's sleep never ends an agent whose stop is still
    /// under way.
    @Test func machineSleepDoesNotCountTowardTheStopBound() async {
        // Arrange
        let time = ManualTimeSource()
        let feed = AgentEventFeed()
        let exits = CountingExit()
        let bound = StopBound(time: time.timeSource, exit: exits)
        let running = time.activity.root("test.stopBound") { await bound.run(feed.stopRequests) }
        feed.requestStop(.applicationTermination)
        await time.settle()

        // Act
        await time.sleepMachine(for: .seconds(3_600))
        let afterSleep = exits.count
        running.cancel()
        await running.value

        // Assert
        #expect(afterSleep == 0)
        #expect(exits.count == 0)
    }

    /// Without a stop request the bound arms no timer, so an hour of awake time ends nothing.
    @Test func boundWithoutAStopRequestArmsNothing() async {
        // Arrange
        let time = ManualTimeSource()
        let feed = AgentEventFeed()
        let exits = CountingExit()
        let bound = StopBound(time: time.timeSource, exit: exits)
        let running = time.activity.root("test.stopBound") { await bound.run(feed.stopRequests) }
        await time.settle()

        // Act
        let sleepers = time.sleeperCount
        await time.advance(by: .seconds(3_600))
        running.cancel()
        await running.value

        // Assert
        #expect(sleepers == 0)
        #expect(exits.count == 0)
    }
}

/// Counts the process exits a bound asked for instead of ending the test process.
final class CountingExit: ProcessExit {
    /// The exits so far.
    private let exits = Mutex(0)

    /// How many times the bound ended the process.
    var count: Int {
        exits.withLock { $0 }
    }

    /// Counts one exit.
    func exit() {
        exits.withLock { $0 += 1 }
    }
}
