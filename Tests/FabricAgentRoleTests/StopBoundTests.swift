import FabricAgentRole
import FabricCore
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The 5-second bound of the headless role's stop (backbone 3.3, PN 1.2.4): it counts on the role's clock from the
/// first stop request, `SIGTERM` or AppKit's termination request, and ends the process when the stop has not ended it
/// first; without a request it arms nothing.
@Suite
struct StopBoundTests {
    /// Either stop request starts the bound, `SIGTERM` and AppKit's termination request alike (`AgentDelegate` relies on
    /// the latter): the process is still alive a nanosecond before 5 s of awake time and is ended exactly once at 5 s,
    /// and the lifecycle hears `terminate` as well.
    @Test(arguments: [StopRequest.sigterm, .applicationTermination])
    func stopRequestEndsTheProcessAfterFiveSecondsOfAwakeTime(request: StopRequest) async {
        // Arrange
        let time = ManualTimeSource()
        let feed = AgentEventFeed()
        let exits = CountingExit()
        let bound = StopBound(time: time.timeSource, exit: exits)
        let running = time.activity.root("test.stopBound") { await bound.run(feed.stopRequests) }
        await time.settle()

        // Act
        feed.requestStop(request)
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

    /// The role arms the bound before it composes the process: a stop request that arrives while composition is still
    /// under way ends the process 5 s after its arrival, though composition has not finished, and the role's exit status
    /// is composition's once it does.
    @Test func stopRequestDuringCompositionEndsTheProcessAfterFiveSeconds() async {
        // Arrange
        let time = ManualTimeSource()
        let feed = AgentEventFeed()
        let exits = CountingExit()
        let bound = StopBound(time: time.timeSource, exit: exits)
        let composition = TrackedStream<Int32>.makeStream(bufferingPolicy: .unbounded)
        let running = time.activity.root("test.agentRole") {
            await bound.guarding(feed.stopRequests, in: time.activity) {
                for await status in composition.stream {
                    return status
                }
                return EXIT_FAILURE
            }
        }
        await time.settle()

        // Act
        feed.requestStop(.sigterm)
        await time.settle()
        await time.advance(by: StopBound.duration - .nanoseconds(1))
        let beforeBound = exits.count
        await time.advance(by: .nanoseconds(1))
        let atBound = exits.count
        composition.continuation.yield(EX_CONFIG)
        let status = await running.value

        // Assert
        #expect(beforeBound == 0)
        #expect(atBound == 1)
        #expect(status == EX_CONFIG)
        #expect(time.sleeperCount == 0)
    }

    /// Work that returns cancels the bound, so the role's status reaches its `_exit` at once instead of waiting for a
    /// stop request that never comes, and a later request arms no timer.
    @Test func guardedWorkThatReturnsCancelsTheBound() async {
        // Arrange
        let time = ManualTimeSource()
        let feed = AgentEventFeed()
        let exits = CountingExit()
        let bound = StopBound(time: time.timeSource, exit: exits)
        let returned = Mutex<Int32?>(nil)

        // Act
        let running = time.activity.root("test.agentRole") {
            let status = await bound.guarding(feed.stopRequests, in: time.activity) { EX_CONFIG }
            returned.withLock { $0 = status }
        }
        await time.settle()
        let statusBeforeAnyRequest = returned.withLock { $0 }
        feed.requestStop(.sigterm)
        await time.advance(by: .seconds(3_600))
        await running.value

        // Assert
        #expect(statusBeforeAnyRequest == EX_CONFIG)
        #expect(exits.count == 0)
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
