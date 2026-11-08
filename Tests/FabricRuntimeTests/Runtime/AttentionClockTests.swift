import FabricCore
import FabricRuntime
import FabricStore
@testable import FabricWork
import FabricTestTime
import Testing

/// The runtime's instants come from the process's injected continuous clock (backbone 3.7, CR-W6-4): the commit
/// contexts the attention source supplies and the clock a host's receipt gate judges facts on.
struct AttentionClockTests {
    /// A context taken after the process clock moved an hour begins an hour after the clock's start, and its input
    /// recency is refreshed at that instant: the system clock behind the injected one never shows.
    @Test func attentionContextBeginsAtTheInjectedClocksInstant() async {
        // Arrange
        let clock = ManualTimeSource()
        let time = clock.timeSource
        let attention = AttentionSource(idle: RecentInput(), time: time)
        let start = time.continuousNow
        attention.publish(.app(AppAttention(window: .keyAndVisible, session: .active, lastInput: .last(start), timeline: .none)))
        await clock.advance(by: .seconds(3_600))

        // Act
        let context = attention.context(receivedAt: start)

        // Assert
        #expect(start.duration(to: context.now) == .seconds(3_600))
        guard case .app(let facts) = context.attention else {
            Issue.record("no app facts: \(context.attention)")
            return
        }
        #expect(facts.lastInput == .last(start.advanced(by: .seconds(3_599))))
    }

    /// The work contexts the owner gives its intent engine, job drain and command importer, taken after the process
    /// clock moved an hour, begin and are received at the moved instant, with input recency refreshed there.
    @Test func workContextBeginsAtTheInjectedClocksInstant() async {
        // Arrange
        let clock = ManualTimeSource()
        let time = clock.timeSource
        let attention = AttentionSource(idle: RecentInput(), time: time)
        let start = time.continuousNow
        attention.publish(.app(AppAttention(window: .keyAndVisible, session: .active, lastInput: .last(start), timeline: .none)))
        let contexts = attention.workContexts
        await clock.advance(by: .seconds(3_600))

        // Act
        let context = contexts.context(on: time)

        // Assert
        #expect(start.duration(to: context.now) == .seconds(3_600))
        #expect(start.duration(to: context.receivedAt) == .seconds(3_600))
        guard case .app(let facts) = context.attention else {
            Issue.record("no app facts: \(context.attention)")
            return
        }
        #expect(facts.lastInput == .last(start.advanced(by: .seconds(3_599))))
    }

    /// The instant clock over a time source reads the injected clock and wakes a sleeper when that clock reaches the
    /// deadline, however little real time passed.
    @Test func timeSourceInstantClockReadsAndSleepsOnTheInjectedClock() async {
        // Arrange
        let clock = ManualTimeSource()
        let instants = TimeSourceInstantClock(clock.timeSource)
        let start = instants.now()
        let sleeper = clock.activity.throwingRoot("test.sleeper") { try await instants.sleep(until: start.advanced(by: .seconds(130))) }
        await clock.settle()

        // Act
        await clock.advance(by: .seconds(130))
        let sleepersAfterTheDeadline = clock.sleeperCount
        sleeper.cancel()
        let ended = await sleeper.result

        // Assert
        #expect(sleepersAfterTheDeadline == 0)
        #expect((try? ended.get()) != nil)
        #expect(start.duration(to: instants.now()) == .seconds(130))
    }
}
