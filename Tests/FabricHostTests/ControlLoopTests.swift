import FabricCore
@testable import FabricHostKit
import FabricTestTime
import Synchronization
import Testing

/// The host's control loop leaves no line task behind (PN 4.4, BB CR-W13-14): every line runs as a tracked child of the
/// caller's activity in a group that frees each child once its handler returned. The pre-2298d472 loop added each line
/// to a plain task group it never awaited, which kept every ended child for the host's life; the oracle here is exact
/// counts (`host.controlLines`, the activity's live and retained tasks) read after `quiescent()`, never a heap reading
/// or a clock (docs/TESTING.md rule 3).
struct ControlLoopTests {
    /// The census's live control-line counter.
    private static let lines = CensusMeasure.live(CensusName("host.controlLines"))
    /// The control lines each test feeds: the number the deleted heap test sent a real host.
    private static let lineCount = 4_000
    /// The label the loop gives each line's child task.
    private static let lineLabel = "host.controlLine"
    /// The label of the root that runs the loop in these tests.
    private static let loopLabel = "host.controlLoop"

    /// 4,000 answered lines leave no live line task: each ran as its own tracked child, the census counts no line, and
    /// the activity holds only the loop parked at its input, with no ended child retained.
    @Test func answeredControlLinesLeaveNoLiveLineTask() async throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let activity = Activity.tracked()
        let input = TrackedStream<String>.makeStream()
        let runners = LabelTally()
        let before = census.snapshot()
        let loop = ControlLoop(census: census)
        let running = activity.root(Self.loopLabel) {
            await loop.run(lines: input.stream) { _ in
                runners.record(Activity.currentLabel)
                return {}
            }
        }

        // Act
        for index in 0..<Self.lineCount {
            input.continuation.yield("status \(index)")
        }
        await activity.quiescent()
        let answered = activity.snapshot
        let liveLines = census.snapshot()[Self.lines]
        let difference = try census.snapshot().difference(from: before)
        input.continuation.finish()
        await running.value

        // Assert
        #expect(runners.counts == [Self.lineLabel: Self.lineCount])
        #expect(loop.answered == Self.lineCount)
        #expect(liveLines == 0)
        #expect(difference.isEmpty)
        #expect(answered?.live == 1)
        #expect(answered?.parked == [Self.loopLabel])
        #expect(answered?.retained == 0)
        #expect(answered?.imbalances == 0)
    }

    /// A line held at a gate while the 3,999 lines after it are answered is the one live line: the census counts one,
    /// and the activity holds the loop and that line's task, nothing retained; once the line is let go, both are back
    /// at the loop alone.
    @Test func aHeldLineIsTheOnlyLiveLineTaskWhileTheLinesAfterItAreAnswered() async throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let activity = Activity.tracked()
        let input = TrackedStream<String>.makeStream()
        let gate = ClockFreeLatch()
        let before = census.snapshot()
        let loop = ControlLoop(census: census)
        let running = activity.root(Self.loopLabel) {
            await loop.run(lines: input.stream) { line in
                if line == "held" {
                    await gate.pass()
                }
                return {}
            }
        }
        input.continuation.yield("held")
        for index in 1..<Self.lineCount {
            input.continuation.yield("status \(index)")
        }
        await activity.quiescent()
        let holding = activity.snapshot
        let liveWhileHeld = census.snapshot()[Self.lines]
        let answeredWhileHeld = loop.answered

        // Act
        gate.open()
        await activity.quiescent()
        let released = activity.snapshot
        let liveAfter = census.snapshot()[Self.lines]
        let difference = try census.snapshot().difference(from: before)
        input.continuation.finish()
        await running.value

        // Assert
        #expect(liveWhileHeld == 1)
        #expect(answeredWhileHeld == Self.lineCount - 1)
        #expect(holding?.live == 2)
        #expect(holding?.parked == [Self.loopLabel, Self.lineLabel])
        #expect(holding?.retained == 0)
        #expect(liveAfter == 0)
        #expect(difference.isEmpty)
        #expect(loop.answered == Self.lineCount)
        #expect(released?.live == 1)
        #expect(released?.parked == [Self.loopLabel])
        #expect(released?.retained == 0)
        #expect(released?.imbalances == 0)
    }
}

/// How many handlers ran under each task label: a line's handler that runs outside a child of its own reads the
/// loop's label, or `nil` outside every tracked task.
private final class LabelTally: Sendable {
    /// Handlers seen per label.
    private let state = Mutex<[String?: Int]>([:])

    /// The counts so far.
    var counts: [String?: Int] {
        state.withLock { $0 }
    }

    /// Counts one handler that ran under `label`.
    func record(_ label: String?) {
        state.withLock { $0[label, default: 0] += 1 }
    }
}
