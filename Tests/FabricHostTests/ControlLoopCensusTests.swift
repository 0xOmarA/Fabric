import FabricCore
@testable import FabricHostKit
import FabricTestTime
import Testing

/// The host's control loop counts each line from its read until its handler returned (`host.controlLines`, backbone
/// 6.4, CR-W13-70) and each handler that returned (`answered`): a held line keeps the live count at one and the answered
/// count at zero, and once every handler returned the census is back where it started. The loop's end is awaited,
/// never a clock.
struct ControlLoopCensusTests {
    /// The counter.
    private static let lines = CensusMeasure.live(CensusName("host.controlLines"))

    /// A line whose handler is held counts one until its handler returns, then the census is back at the baseline.
    @Test func aHeldLineCountsOneUntilItsHandlerReturns() async throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let gate = ClockFreeLatch()
        let (input, feed) = AsyncStream<String>.makeStream()
        let before = census.snapshot()
        let loop = ControlLoop(census: census)
        let running = Task { await loop.run(lines: input) { _ in await gate.pass() } }
        feed.yield("held")
        await gate.untilHeld(atLeast: 1)
        let whileHeld = census.snapshot()[Self.lines]
        let answeredWhileHeld = loop.answered

        // Act
        gate.open()
        feed.finish()
        await running.value

        // Assert
        #expect(whileHeld == 1)
        #expect(answeredWhileHeld == 0)
        #expect(loop.answered == 1)
        #expect(loop.live == 0)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }

    /// Two hundred lines, every tenth one empty, count exactly their 180 non-empty lines while every handler is held; once
    /// the handlers answered, no line is counted and no line was closed twice.
    @Test func heldLinesCountOnceEachAndAnsweredLinesLeaveTheCensusAtItsBaseline() async throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let gate = ClockFreeLatch()
        let answered = CountWaiters()
        let (input, feed) = AsyncStream<String>.makeStream()
        let before = census.snapshot()
        let loop = ControlLoop(census: census)
        let running = Task {
            await loop.run(lines: input) { _ in
                await gate.pass()
                answered.increment()
            }
        }
        for index in 0..<200 {
            feed.yield(index.isMultiple(of: 10) ? "" : "line \(index)")
        }
        await gate.untilHeld(atLeast: 180)
        let whileHeld = census.snapshot()[Self.lines]

        // Act
        gate.open()
        feed.finish()
        await running.value

        // Assert
        #expect(whileHeld == 180)
        #expect(answered.count == 180)
        #expect(loop.answered == 180)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }
}
