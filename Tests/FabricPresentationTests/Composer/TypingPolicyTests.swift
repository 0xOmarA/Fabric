import FabricPresentation
import Testing

/// The typing notifications rule (ES 1.8.6 rule 11): start at the first keystroke, refresh every 20 s, stop on send,
/// never more than one notification per 4 s.
@Suite
struct TypingPolicyTests {
    /// Keystrokes over 45 s announce typing at 0 s, 20 s and 40 s only, and a stop 1 s after the last announcement
    /// is suppressed while one 10 s later is sent.
    @Test func typingIsAnnouncedAtStartAndEveryTwentySecondsAndStopsAreSpaced() {
        // Arrange
        let start = ContinuousClock.now
        var policy = TypingPolicy()
        var spaced = TypingPolicy()

        // Act
        let decisions = stride(from: 0, through: 45, by: 1).map { policy.keystroke(at: start.advanced(by: .seconds($0))) }
        let announcedAt = decisions.enumerated().filter { $0.element == .send(.typing) }.map(\.offset)
        let earlyStop = policy.ended(at: start.advanced(by: .seconds(41)))
        _ = spaced.keystroke(at: start)
        let lateStop = spaced.ended(at: start.advanced(by: .seconds(10)))

        // Assert
        #expect(announcedAt == [0, 20, 40])
        #expect(earlyStop == .wait)
        #expect(lateStop == .send(.stopped))
    }
}
