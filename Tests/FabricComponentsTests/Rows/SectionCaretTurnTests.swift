import AppKit
import FabricComponents
import FabricTestTime
import Testing

/// A person's fold turns the section caret through its quarter over Slack's turn, in steps a test can follow on a manual
/// clock, where it used to snap; a zero duration, as Reduce Motion asks, swaps it at once.
@MainActor
@Suite
struct SectionCaretTurnTests {
    /// Folding and unfolding: the caret starts where it was, moves toward its new direction at every step without going
    /// back, is part-way through the quarter halfway through the time, and ends pointing the new way. A caret that snaps
    /// waits on no clock, so the steps stop at once and the test fails rather than waiting for a step that never comes.
    @Test(arguments: [true, false])
    func theCaretTurnsThroughItsQuarterOverTheTurn(ahead: Bool) async throws {
        // Arrange
        let caret = SectionCaretView()
        caret.pointsAhead = !ahead
        let clock = ManualClock()
        caret.pause = { try await clock.sleep(for: $0) }
        let seconds = SectionCaretView.turnSeconds
        let steps = SectionCaretView.steps(for: seconds)
        let step = Duration.seconds(seconds / Double(steps))
        let ending = AsyncStream<Void>.makeStream()
        var endings = ending.stream.makeAsyncIterator()
        let start: CGFloat = ahead ? 0 : 1
        let target: CGFloat = ahead ? 1 : 0

        // Act
        caret.point(ahead: ahead, turningFor: seconds) {
            ending.continuation.yield()
            ending.continuation.finish()
        }
        let pointsAheadAtOnce = caret.pointsAhead
        let turning = caret.isTurning
        var seen: [CGFloat] = []
        for _ in 0..<steps where caret.isTurning {
            await clock.sleepers(atLeast: 1)
            seen.append(caret.turn)
            await clock.advance(by: step)
        }
        let ended: Void? = await endings.next()
        let last = caret.turn

        // Assert
        #expect(pointsAheadAtOnce == ahead)
        #expect(turning, "the caret turns over the duration instead of snapping")
        #expect(seen.count == steps, "a step at every tick of the turn: \(seen)")
        #expect(seen.first == start, "the turn starts where the caret pointed: \(seen)")
        #expect(zip(seen, seen.dropFirst()).allSatisfy { ahead ? $0.0 < $0.1 : $0.0 > $0.1 }, "every step moves on: \(seen)")
        let middle = seen.count > steps / 2 ? seen[steps / 2] : start
        #expect(middle > 0.05 && middle < 0.95, "halfway through the time the caret is part-way through the quarter: \(seen)")
        #expect(ended != nil && last == target)
    }

    /// A zero duration swaps the caret at once and waits for nothing.
    @Test func aZeroTurnSwapsAtOnce() {
        // Arrange
        let caret = SectionCaretView()
        caret.pause = { _ in Issue.record("a swap waits for nothing") }
        var ended = false

        // Act
        caret.point(ahead: true, turningFor: 0) { ended = true }

        // Assert
        #expect(caret.turn == 1 && caret.pointsAhead && ended)
    }
}
