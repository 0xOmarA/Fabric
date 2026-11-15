import FabricCore
@testable import FabricHostKit
import FabricTestTime
import Synchronization
import Testing

/// The host's control loop counts each line from its read until its answer is about to be written (`host.controlLines`,
/// backbone 6.4, CR-W13-70) and each answer written (`answered`): a held line keeps the live count at one and the answered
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
        let running = Task {
            await loop.run(lines: input) { _ in
                await gate.pass()
                return {}
            }
        }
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
                return {}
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

    /// While the input stays open, `untilAnswered` returns on the answer of the fiftieth line fed: by then every line
    /// is answered and none is live, with nothing but the answers awaited.
    @Test func untilAnsweredReturnsOnceEveryFedLineIsAnsweredWhileTheInputStaysOpen() async throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let (input, feed) = AsyncStream<String>.makeStream()
        let loop = ControlLoop(census: census)
        let running = Task { await loop.run(lines: input) { _ in {} } }
        for index in 0..<50 {
            feed.yield("line \(index)")
        }

        // Act
        let wait = await loop.untilAnswered(50)
        let answered = loop.answered
        let live = loop.live
        feed.finish()
        await running.value

        // Assert
        #expect(wait == .reached)
        #expect(answered == 50)
        #expect(live == 0)
        #expect(census.snapshot()[Self.lines] == 0)
    }

    /// A line stops counting before its answer is written, so a client that reads the census as its next line once the
    /// answer arrived never finds the line before still counted. The answer's writer reads the census as it writes, the
    /// earliest any client could read it: it finds no line live and none answered. Closing the count after the write
    /// let a census read on a loaded Mac see the answered line (`AgentAccessConnectionCountTests`, 2026-11-15).
    @Test func aLineStopsCountingBeforeItsAnswerIsWritten() async throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let (input, feed) = AsyncStream<String>.makeStream()
        let before = census.snapshot()
        let loop = ControlLoop(census: census)
        let atWrite = Mutex<[[Int]]>([])
        let running = Task {
            await loop.run(lines: input) { _ in
                { atWrite.withLock { $0.append([census.snapshot()[Self.lines], loop.answered]) } }
            }
        }

        // Act
        feed.yield("status")
        let wait = await loop.untilAnswered(1)
        feed.finish()
        await running.value

        // Assert
        #expect(wait == .reached)
        #expect(atWrite.withLock { $0 } == [[0, 0]])
        #expect(loop.answered == 1)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }
}
