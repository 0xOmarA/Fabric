import FabricCore
@testable import FabricHost
import FabricTestTime
import Testing

/// The host's control loop counts each line from its read until its handler returned (`host.controlLines`, backbone
/// 6.4, CR-W13-70): a held line keeps the count at one, and once every handler returned the census is back where it
/// started. The loop's end is awaited, never a clock.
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
        let loop = Task { await ControlLoop.run(lines: input, census: census) { _ in await gate.pass() } }
        feed.yield("held")
        await gate.untilHeld(atLeast: 1)
        let whileHeld = census.snapshot()[Self.lines]

        // Act
        gate.open()
        feed.finish()
        await loop.value

        // Assert
        #expect(whileHeld == 1)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }

    /// Two hundred answered lines, empty lines among them, leave no line counted and no line closed twice.
    @Test func answeredLinesLeaveTheCensusAtItsBaseline() async throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let answered = CountWaiters()
        let (input, feed) = AsyncStream<String>.makeStream()
        let before = census.snapshot()
        let loop = Task { await ControlLoop.run(lines: input, census: census) { _ in answered.increment() } }

        // Act
        for index in 0..<200 {
            feed.yield(index.isMultiple(of: 10) ? "" : "line \(index)")
        }
        feed.finish()
        await loop.value

        // Assert
        #expect(answered.count == 180)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }
}
