import FabricCore
import FabricPresentation
import FabricTestTime
import Testing

/// The typing policy's idle rule (`typing_notifications.md` 23 to 31; ES 1.8.6 rule 11; R087): a user shown as typing
/// who stops for `TypingPolicy.idleLimit` with text left in the field is announced as stopped, once, while a user who
/// keeps typing is never stopped and is refreshed as before. Instants are offsets from one reading of a manual clock.
@Suite
struct TypingIdleTests {
    /// The idle limit is 5 s, shorter than the server's 10 s timeout, so the stop is what clears the user.
    @Test func idleLimitIsFiveSecondsAndShorterThanTheServerTimeout() {
        // Arrange
        let limit = TypingPolicy.idleLimit

        // Act
        let shorter = limit < TypingPolicy.serverTimeout

        // Assert
        #expect(limit == .seconds(5))
        #expect(shorter)
    }

    /// A keystroke at t0, then nothing: no stop just before t0 + 5 s, one stop at t0 + 5 s, none after it.
    @Test func pauseAfterTheLastKeystrokeSendsOneStop() {
        // Arrange
        let start = ManualTimeSource().timeSource.continuousNow
        var policy = TypingPolicy()
        let started = policy.keystroke(at: start)

        // Act
        let early = policy.idle(at: start + .seconds(5) - .milliseconds(1))
        let due = policy.idle(at: start + .seconds(5))
        let again = policy.idle(at: start + .seconds(9))

        // Assert
        #expect(started == .send(.typing))
        #expect(early == .wait)
        #expect(due == .send(.stopped))
        #expect(again == .wait)
        #expect(policy.stopDeadline == .none)
    }

    /// Keystrokes every 2 s for 12 s never fall idle at any of their own instants or between them, and refresh at 6 s
    /// and 12 s as before.
    @Test func keystrokesEveryTwoSecondsSendNoStopAndRefreshAtSixSeconds() {
        // Arrange
        let start = ManualTimeSource().timeSource.continuousNow
        var policy = TypingPolicy()
        var decisions: [TypingDecision] = []

        // Act
        for second in stride(from: 0, through: 12, by: 2) {
            decisions.append(policy.idle(at: start + .seconds(second) - .milliseconds(1)))
            decisions.append(policy.keystroke(at: start + .seconds(second)))
        }
        let deadline = policy.stopDeadline

        // Assert
        #expect(!decisions.contains(.send(.stopped)))
        #expect(decisions.filter { $0 == .send(.typing) }.count == 3)
        #expect(deadline == .at(start + .seconds(17)))
    }

    /// The deadline follows the last committed keystroke while typing is announced, and there is none before the first
    /// keystroke or after a stop on send.
    @Test func stopDeadlineFollowsTheLastKeystrokeWhileTypingIsAnnounced() {
        // Arrange
        let start = ManualTimeSource().timeSource.continuousNow
        var policy = TypingPolicy()
        let before = policy.stopDeadline

        // Act
        _ = policy.keystroke(at: start)
        _ = policy.keystroke(at: start + .seconds(3))
        let typing = policy.stopDeadline
        _ = policy.ended(at: start + .seconds(4))
        let sent = policy.stopDeadline

        // Assert
        #expect(before == .none)
        #expect(typing == .at(start + .seconds(8)))
        #expect(sent == .none)
    }
}
