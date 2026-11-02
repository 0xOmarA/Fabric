import FabricPresentation
import FabricSync
import FabricTestTime
import Testing

/// The typing notifications rule (ES 1.8.6 rule 11, DC 12.1 `sync.typing`): a start at the first keystroke, a refresh
/// before the server timeout the last start carried runs out, a stop at once on send or clear whenever a start was
/// sent, and starts at most one per 4 s. Every instant is a fixed offset from the start of a manual clock nothing
/// advances, so the timeline is the test's own and no real time is read.
@Suite
struct TypingPolicyTests {
    /// The server timeout DC sends with every start.
    static let serverTimeout = Duration.milliseconds(PublishTypingKind.serverTimeoutMilliseconds)

    /// The decisions for keystrokes at each of `offsets` after `start`.
    static func keystrokes(_ policy: inout TypingPolicy, from start: ContinuousClock.Instant, at offsets: [Duration]) -> [TypingDecision] {
        offsets.map { policy.keystroke(at: start + $0) }
    }

    /// A user typing one key a second for a minute is announced at 0 s and again every 6 s, so no two starts are as
    /// far apart as the server's 10 s timeout and the user never disappears from other clients while typing.
    @Test func continuousTypingIsRefreshedBeforeTheServerTimeoutRunsOut() {
        // Arrange
        let start = ManualClock().continuousInstant
        var policy = TypingPolicy()
        let offsets = (0...60).map { Duration.seconds($0) }

        // Act
        let decisions = Self.keystrokes(&policy, from: start, at: offsets)
        let announced = zip(offsets, decisions).filter { $0.1 == .send(.typing) }.map(\.0)
        let gaps = zip(announced.dropFirst(), announced).map { $0 - $1 }

        // Assert
        #expect(announced == stride(from: 0, through: 60, by: 6).map { Duration.seconds($0) })
        #expect(gaps.allSatisfy { $0 < Self.serverTimeout })
        #expect(TypingPolicy.refresh < Self.serverTimeout)
    }

    /// A send or clear right after the start, 1 s after it and just before 4 s after it each sends the stop at once:
    /// the start's spacing never holds a stop back.
    @Test func sendOrClearRightAfterTheStartAlwaysSendsTheStop() {
        // Arrange
        let start = ManualClock().continuousInstant
        let endings: [Duration] = [.zero, .seconds(1), .milliseconds(3_999)]
        var policies = endings.map { _ in TypingPolicy() }
        let starts = policies.indices.map { policies[$0].keystroke(at: start) }

        // Act
        let stops = endings.indices.map { policies[$0].ended(at: start + endings[$0]) }

        // Assert
        #expect(starts == [.send(.typing), .send(.typing), .send(.typing)])
        #expect(stops == [.send(.stopped), .send(.stopped), .send(.stopped)])
    }

    /// A send 1 s after a refresh sends the stop at once.
    @Test func sendRightAfterARefreshSendsTheStop() {
        // Arrange
        let start = ManualClock().continuousInstant
        var policy = TypingPolicy()
        let decisions = Self.keystrokes(&policy, from: start, at: [.zero, .seconds(3), .seconds(6)])

        // Act
        let stop = policy.ended(at: start + .seconds(7))

        // Assert
        #expect(decisions == [.send(.typing), .wait, .send(.typing)])
        #expect(stop == .send(.stopped))
    }

    /// Ending a composer that announced nothing, or ending twice, sends no stop.
    @Test func endingWithoutAnAnnouncedStartSendsNothing() {
        // Arrange
        let start = ManualClock().continuousInstant
        var fresh = TypingPolicy()
        var twice = TypingPolicy()
        _ = twice.keystroke(at: start)
        _ = twice.ended(at: start + .seconds(1))

        // Act
        let freshStop = fresh.ended(at: start)
        let secondStop = twice.ended(at: start + .seconds(10))

        // Assert
        #expect(freshStop == .wait)
        #expect(secondStop == .wait)
    }

    /// After a stop, the next start waits until 4 s after the stop: a keystroke at 3 s after it announces nothing,
    /// one at 4 s announces typing.
    @Test func startAfterAStopKeepsTheSpacing() {
        // Arrange
        let start = ManualClock().continuousInstant
        var policy = TypingPolicy()
        _ = policy.keystroke(at: start)
        let stop = policy.ended(at: start + .seconds(1))

        // Act
        let decisions = Self.keystrokes(&policy, from: start, at: [.seconds(4), .seconds(5)])

        // Assert
        #expect(stop == .send(.stopped))
        #expect(decisions == [.wait, .send(.typing)])
    }
}
