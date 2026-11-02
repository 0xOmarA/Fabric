import FabricCore
import FabricPresentation
import FabricTestTime
import Testing

/// One account's typing ledger (ES 1.8.6 rule 11; R087): starting to compose in room B stops room A first, a released
/// room and every room at window close or quit are stopped once, never a room that was not announced, and a pause is
/// stopped by the ledger's one timer on the injected clock when the composer's policy says so.
@MainActor
@Suite
struct TypingLedgerTests {
    /// Room A.
    static let roomA = try! RoomId("!a:example.org")
    /// Room B.
    static let roomB = try! RoomId("!b:example.org")
    /// Room C, never typed in.
    static let roomC = try! RoomId("!c:example.org")

    /// A ledger on `time` recording what it sends into `sent`.
    static func ledger(time: ManualTimeSource, sent: SentTyping) -> TypingLedger {
        TypingLedger(time: time.timeSource) { room, state in sent.record(room, state) }
    }

    /// A start in A, then a start in B: A's stop goes out before B's start.
    @Test func keystrokeInAnotherRoomStopsTheFirstRoomBeforeTheStart() {
        // Arrange
        let sent = SentTyping()
        let ledger = Self.ledger(time: ManualTimeSource(), sent: sent)
        ledger.deliver(.typing, in: Self.roomA)

        // Act
        ledger.deliver(.typing, in: Self.roomB)

        // Assert
        #expect(sent.notices == [TypingNotice(Self.roomA, .typing), TypingNotice(Self.roomA, .stopped), TypingNotice(Self.roomB, .typing)])
        #expect(ledger.announced == [Self.roomB])
    }

    /// Releasing A stops it once; the composer's own stop that follows is not sent again.
    @Test func releasingARoomStopsItOnce() {
        // Arrange
        let sent = SentTyping()
        let ledger = Self.ledger(time: ManualTimeSource(), sent: sent)
        ledger.deliver(.typing, in: Self.roomA)

        // Act
        ledger.release(Self.roomA)
        ledger.deliver(.stopped, in: Self.roomA)
        ledger.release(Self.roomA)

        // Assert
        #expect(sent.notices == [TypingNotice(Self.roomA, .typing), TypingNotice(Self.roomA, .stopped)])
    }

    /// With A announced and C never typed in, closing the window stops A once and sends nothing for C.
    @Test func releaseAllStopsEveryAnnouncedRoomAndNoOther() {
        // Arrange
        let sent = SentTyping()
        let ledger = Self.ledger(time: ManualTimeSource(), sent: sent)
        ledger.deliver(.typing, in: Self.roomA)

        // Act
        ledger.releaseAll()
        ledger.releaseAll()

        // Assert
        #expect(sent.notices == [TypingNotice(Self.roomA, .typing), TypingNotice(Self.roomA, .stopped)])
        #expect(!sent.notices.contains { $0.room == Self.roomC })
        #expect(ledger.announced.isEmpty)
    }

    /// A composer typed at t0 and left alone is stopped by the ledger's timer exactly at t0 + 5 s, and the timer ends.
    @Test func pauseIsStoppedByTheLedgersTimerOnTheInjectedClock() async {
        // Arrange
        let time = ManualTimeSource()
        let sent = SentTyping()
        let ledger = Self.ledger(time: time, sent: sent)
        let composer = PolicyComposer(time: time.timeSource)
        ledger.deliver(composer.keystroke(), in: Self.roomA)
        ledger.typed(in: Self.roomA, by: composer, stopsAt: composer.typingStopDeadline)
        await time.settle()

        // Act
        await time.advance(by: TypingPolicy.idleLimit - .milliseconds(1))
        let early = sent.notices
        await time.advance(by: .milliseconds(1))

        // Assert
        #expect(early == [TypingNotice(Self.roomA, .typing)])
        #expect(sent.notices == [TypingNotice(Self.roomA, .typing), TypingNotice(Self.roomA, .stopped)])
        #expect(ledger.announced.isEmpty)
        #expect(time.sleeperCount == 0)
    }

    /// A composer typed in again before the deadline moves it: the timer wakes at the first deadline, finds the user still
    /// typing, and stops the room only 5 s after the last keystroke.
    @Test func keystrokeBeforeTheDeadlineMovesTheStop() async {
        // Arrange
        let time = ManualTimeSource()
        let sent = SentTyping()
        let ledger = Self.ledger(time: time, sent: sent)
        let composer = PolicyComposer(time: time.timeSource)
        ledger.deliver(composer.keystroke(), in: Self.roomA)
        ledger.typed(in: Self.roomA, by: composer, stopsAt: composer.typingStopDeadline)
        await time.settle()
        await time.advance(by: .seconds(3))
        _ = composer.keystroke()
        ledger.typed(in: Self.roomA, by: composer, stopsAt: composer.typingStopDeadline)

        // Act
        await time.advance(by: .seconds(2))
        let atFirstDeadline = sent.notices
        await time.advance(by: .seconds(3))

        // Assert
        #expect(atFirstDeadline == [TypingNotice(Self.roomA, .typing)])
        #expect(sent.notices == [TypingNotice(Self.roomA, .typing), TypingNotice(Self.roomA, .stopped)])
        #expect(time.sleeperCount == 0)
    }
}

/// A composer of the ledger's tests: a real typing policy read on the test's clock.
@MainActor
final class PolicyComposer: TypingComposer {
    /// The policy.
    private var policy = TypingPolicy()
    /// The clocks.
    private let time: TimeSource

    /// A composer measuring on `time`.
    init(time: TimeSource) {
        self.time = time
    }

    /// A committed keystroke now; the typing state it announces (a stop when it announces nothing, which the ledger
    /// drops for a room not announced).
    func keystroke() -> TypingState {
        policy.keystroke(at: time.continuousNow) == .send(.typing) ? .typing : .stopped
    }

    /// The policy's idle decision.
    func typingIdle(at now: ContinuousClock.Instant) -> TypingDecision {
        policy.idle(at: now)
    }

    /// The policy's deadline.
    var typingStopDeadline: TypingStopDeadline {
        policy.stopDeadline
    }

    /// The policy records a stop.
    func typingReleased(at now: ContinuousClock.Instant) {
        _ = policy.ended(at: now)
    }
}

/// What a ledger sent, in order.
@MainActor
final class SentTyping {
    /// The notices.
    private(set) var notices: [TypingNotice] = []

    /// Records one notice.
    func record(_ room: RoomId, _ state: TypingState) {
        notices.append(TypingNotice(room, state))
    }
}

/// One typing notice a ledger sent.
struct TypingNotice: Equatable {
    /// The room.
    let room: RoomId
    /// The state.
    let state: TypingState

    /// A notice of `state` for `room`.
    init(_ room: RoomId, _ state: TypingState) {
        self.room = room
        self.state = state
    }
}
