import FabricCore
@testable import FabricHostKit
import FabricTestTime
import Synchronization
import Testing

/// A manual host's advance alone (`advanceClock` with `untilOutside`, PN 4.4; ES 1.13.8): it wakes its sleepers deadline
/// by deadline and stops after the first wake that put an exchange on the wire or posted a signal, at a whole
/// millisecond, so a timeline moves every other clock to that instant before the request goes on.
@Suite struct HostAdvanceAloneTests {
    /// A host whose timers only poll something local wakes at every deadline up to the end of the advance and moves the
    /// whole way.
    @Test func advanceAloneWakesEveryDeadlineToTheEndWhenNothingGoesOutside() async throws {
        // Arrange
        let polling = PollingHost(pollEvery: .seconds(1), polls: 5)

        // Act
        let advanced = try await polling.quiescence.advanceAlone(by: .seconds(10), asleep: false) { 0 }

        // Assert
        #expect(advanced == .seconds(10))
        #expect(polling.wakes == 5)
        #expect(polling.time.continuous.now.offset == .seconds(10))
    }

    /// The wake that put an exchange on the wire ends the advance there: the clocks stand at that instant and no later
    /// sleeper has woken.
    @Test func advanceAloneStopsAfterTheWakeThatPutAnExchangeOnTheWire() async throws {
        // Arrange
        let polling = PollingHost(pollEvery: .seconds(1), polls: 5, exchangeAtPoll: 3)

        // Act
        let advanced = try await polling.quiescence.advanceAlone(by: .seconds(10), asleep: false) { 0 }

        // Assert
        #expect(advanced == .seconds(3))
        #expect(polling.wakes == 3)
        #expect(polling.time.continuous.now.offset == .seconds(3))
    }

    /// A signal posted at a wake ends the advance there too.
    @Test func advanceAloneStopsAfterTheWakeThatPostedASignal() async throws {
        // Arrange
        let polling = PollingHost(pollEvery: .seconds(1), polls: 5, postAtPoll: 2)

        // Act
        let advanced = try await polling.quiescence.advanceAlone(by: .seconds(10), asleep: false) { polling.posts }

        // Assert
        #expect(advanced == .seconds(2))
        #expect(polling.wakes == 2)
    }

    /// A wake between two whole milliseconds that goes outside ends the advance on the next whole millisecond, which
    /// the clocks then stand on, so the timeline's other clocks, moved in whole milliseconds, meet it.
    @Test func advanceAloneStoppedBetweenMillisecondsStandsOnTheNextWholeOne() async throws {
        // Arrange
        let polling = PollingHost(pollEvery: .microseconds(1_500), polls: 3, exchangeAtPoll: 1)

        // Act
        let advanced = try await polling.quiescence.advanceAlone(by: .seconds(1), asleep: false) { 0 }

        // Assert
        #expect(advanced == .milliseconds(2))
        #expect(polling.time.continuous.now.offset == .milliseconds(2))
        #expect(polling.wakes == 1)
    }
}

/// A host's clocks with one tracked task that wakes every `pollEvery`, `polls` times, and at chosen wakes puts an
/// exchange on the wire (the census's `net.inFlight` opened) or posts a signal.
private final class PollingHost: Sendable {
    /// The host's manual clocks.
    let time = ManualTimeSource()
    /// The quiescence over them and the exchange count.
    let quiescence: HostQuiescence
    /// The exchanges on the wire.
    private let exchanges: LiveCounter
    /// Wakes and posts so far.
    private let counts = PollCounter()

    /// The host with its poller parked at its first sleep.
    init(pollEvery interval: Duration, polls: Int, exchangeAtPoll: Int? = nil, postAtPoll: Int? = nil) {
        let exchanges = ResourceCensus.standalone().counter(CensusName("net.inFlight"))
        self.exchanges = exchanges
        quiescence = HostQuiescence(time: time, exchanges: exchanges)
        let clock = OpenedClock.continuous(of: time.timeSource)
        let counts = counts
        _ = time.activity.root("test.poller") {
            for poll in 1...polls {
                try? await clock.sleep(for: interval)
                counts.wake()
                if poll == exchangeAtPoll {
                    exchanges.opened()
                }
                if poll == postAtPoll {
                    counts.post()
                }
            }
        }
    }

    /// How many times the poller woke.
    var wakes: Int {
        counts.wakes
    }

    /// How many signals it posted.
    var posts: Int {
        counts.posts
    }
}

/// A poller's counts, shared with its task.
private final class PollCounter: Sendable {
    /// Wakes and posts so far.
    private let state = Mutex(PollCounts())

    /// Counts a wake.
    func wake() {
        state.withLock { $0.wakes += 1 }
    }

    /// Counts a post.
    func post() {
        state.withLock { $0.posts += 1 }
    }

    /// Wakes so far.
    var wakes: Int {
        state.withLock { $0.wakes }
    }

    /// Posts so far.
    var posts: Int {
        state.withLock { $0.posts }
    }
}

/// A poller's counts.
private struct PollCounts {
    /// Wakes so far.
    var wakes = 0
    /// Posts so far.
    var posts = 0
}
