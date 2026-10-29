import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricTestHarness

/// Tests of the line buffer's waits (ES 1.13.1): a wait ends when its line arrives, when the stream ends or when its
/// task is cancelled, and never because time passed. Lines are appended by the test itself, so every outcome is fixed
/// by the order of the test's own calls.
@Suite(.scratchDirectory) struct LineBufferWaitTests {
    /// A wait takes the first line its predicate accepts, not a later one, whether the lines arrive while it waits
    /// or before it registered, and leaves no watcher behind.
    @Test func lineWaitTakesTheFirstLineItsPredicateAccepts() async {
        // Arrange
        let buffer = LineBuffer()
        let wait = Task { await buffer.firstLine { $0.hasPrefix("ready") } }

        // Act
        buffer.append(Data("noise\nready 1\nready 2\n".utf8))
        let outcome = await wait.value

        // Assert
        #expect(outcome == .found("ready 1"))
        #expect(buffer.watcherCount == 0)
    }

    /// A wait for a line that was buffered before the wait began finds it at once, and a wait from a later index skips
    /// it.
    @Test func lineWaitFindsABufferedLineAndSkipsLinesBeforeItsIndex() async {
        // Arrange
        let buffer = LineBuffer()
        buffer.append(Data("ready 1\nother\nready 2\n".utf8))

        // Act
        let fromStart = await buffer.firstLine { $0.hasPrefix("ready") }
        let fromSecond = await buffer.firstLine(from: 1) { $0.hasPrefix("ready") }

        // Assert
        #expect(fromStart == .found("ready 1"))
        #expect(fromSecond == .found("ready 2"))
    }

    /// The end of the stream ends a wait whose line never came, and leaves no watcher registered.
    @Test func lineWaitEndsWhenTheStreamClosesWithoutItsLine() async {
        // Arrange
        let buffer = LineBuffer()
        buffer.append(Data("starting\n".utf8))
        let wait = Task { await buffer.firstLine { $0.contains("Listening") } }

        // Act
        buffer.close()
        let outcome = await wait.value

        // Assert
        #expect(outcome == .ended)
        #expect(buffer.watcherCount == 0)
    }

    /// Cancelling the waiting task ends the wait as cancelled and takes its watcher out, so a hundred waits cancelled
    /// once they watch leave exactly none behind. Each wait signals when its predicate saw the buffered `probe` line,
    /// which happens while it registers its watcher, so every cancellation comes after the registration began.
    @Test func cancelledLineWaitsEndCancelledAndLeaveNoWatcher() async {
        // Arrange
        let buffer = LineBuffer()
        buffer.append(Data("probe\n".utf8))
        let (watching, signal) = AsyncStream.makeStream(of: Void.self)
        let waits = (0..<100).map { _ in
            Task {
                await buffer.firstLine { line in
                    signal.yield()
                    return line == "never"
                }
            }
        }
        var started = 0
        for await _ in watching {
            started += 1
            if started == waits.count {
                break
            }
        }

        // Act
        waits.forEach { $0.cancel() }
        var outcomes: [LineSearch] = []
        for wait in waits {
            outcomes.append(await wait.value)
        }

        // Assert
        #expect(outcomes.allSatisfy { $0 == .cancelled })
        #expect(buffer.watcherCount == 0)
    }

    /// A stream of the lines replays the buffered ones, follows new ones in order, and finishes at the end of the
    /// stream; a partial last line never appears.
    @Test func lineStreamReplaysBufferedLinesThenFollowsUntilTheEnd() async {
        // Arrange
        let buffer = LineBuffer()
        buffer.append(Data("one\n".utf8))
        let stream = buffer.stream()

        // Act
        buffer.append(Data("two\nthr".utf8))
        buffer.append(Data("ee\npartial".utf8))
        buffer.close()
        var received: [String] = []
        for await line in stream {
            received.append(line)
        }

        // Assert
        #expect(received == ["one", "two", "three"])
        #expect(buffer.watcherCount == 0)
    }

    /// A stream from an index beyond the lines buffered so far skips the new lines below that index as well: a wait
    /// for a process's fifth line while it printed one gets the fifth line, not the second.
    @Test func streamFromAnIndexNotReachedYetSkipsTheNewLinesBelowIt() async {
        // Arrange
        let buffer = LineBuffer()
        buffer.append(Data("zero\n".utf8))
        let stream = buffer.stream(from: 3)

        // Act
        buffer.append(Data("one\ntwo\nthree\nfour\n".utf8))
        buffer.close()
        var received: [String] = []
        for await line in stream {
            received.append(line)
        }

        // Assert
        #expect(received == ["three", "four"])
    }
}
