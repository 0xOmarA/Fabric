import FabricCore
import FabricTestTime
import Testing

/// Attention predicates evaluated against the consumer's clock (backbone 2.3; PN 1.7.9, 1.11.3; attack
/// R1-B2).
struct AttentionTests {
    /// A hand-advanced reading of a continuous clock as `ContinuousClock` instants, the type attention facts hold. Its
    /// start is a manual clock's reading (`ManualClock.continuousInstant`), so the test never reads the real clock:
    /// the predicates are pure, and only the distances from the start decide them.
    private struct ManualClock {
        /// The instant the clock started at.
        let start = ManualTimeSource().continuous.continuousInstant
        /// The time advanced so far.
        private(set) var elapsed: Duration = .zero

        /// The current reading.
        var now: ContinuousClock.Instant { start + elapsed }

        /// Moves the clock forward.
        mutating func advance(by duration: Duration) {
            elapsed += duration
        }
    }

    /// An input idle source that reports a fixed idle time.
    private struct FixedIdle: InputIdleSource {
        /// The reported idle time.
        let idle: Duration

        /// The fixed idle time.
        func idleNow() -> Duration { idle }
    }

    /// Facts published once: key window, active session, input at `input`, room `room` at its live edge
    /// with one row visible since `visibleSince`.
    private func published(account: AccountKey, room: RoomId, row: VisibleRowFact, input: ContinuousClock.Instant) -> AttentionFacts {
        .app(
            AppAttention(
                window: .keyAndVisible, session: .active, lastInput: .last(input),
                timeline: .showing(VisibleTimeline(account: account, room: room, thread: .main, liveEdge: .visible, rows: [row]))))
    }

    /// Weaker oracle: the thresholds of PN 1.7.9 and 1.11.3; facts are published once and only the clock
    /// moves, so any reliance on republication would show (attack R1-B2).
    @Test func attentionPredicatesUseTheirClockNotPublication() throws {
        // Arrange
        var clock = ManualClock()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let room = try RoomId("!room:example.org")
        let row = VisibleRowFact(
            event: EventKey(room: room, event: try EventId("$event")), visibleSince: clock.now, authorship: .otherUser)
        let facts = published(account: account, room: room, row: row, input: clock.now)
        var seen: [Bool] = []
        var focused: [Bool] = []

        // Act
        for step in [Duration.milliseconds(500), .milliseconds(500), .seconds(118), .seconds(2), .seconds(178), .seconds(1)] {
            clock.advance(by: step)
            seen.append(facts.isSeen(row: row, at: clock.now))
            focused.append(facts.isFocused(account: account, room: room, thread: .main, at: clock.now))
        }
        let refreshed = facts.refreshingLastInput(idle: .seconds(10), at: clock.now)

        // Assert
        #expect(seen == [false, true, true, false, false, false])
        #expect(focused == [true, true, true, true, true, false])
        #expect(refreshed.isSeen(row: row, at: clock.now))
        #expect(refreshed.isFocused(account: account, room: room, thread: .main, at: clock.now))
        #expect(!facts.isFocused(account: account, room: room, thread: .thread(root: try EventId("$root")), at: clock.start))
    }

    /// The published input instant and the system-wide idle reading are merged by keeping the later one, so a
    /// stale published fact cannot hide recent input elsewhere and an idle reading cannot move recency
    /// backwards (backbone 2.3); the agent's `.none` facts stay `.none`.
    @Test func refreshKeepsTheLaterOfPublishedAndSystemWideInput() throws {
        // Arrange
        let clock = ManualClock()
        let later = clock.start + .seconds(100)
        let facts = AttentionFacts.app(
            AppAttention(window: .keyAndVisible, session: .active, lastInput: .last(later), timeline: .none))
        let idle = FixedIdle(idle: .seconds(50))

        // Act
        let keptPublished = facts.refreshingLastInput(idle: idle.idleNow(), at: clock.start + .seconds(120))
        let tookSystem = facts.refreshingLastInput(idle: idle.idleNow(), at: clock.start + .seconds(200))
        let agent = AttentionFacts.none.refreshingLastInput(idle: .zero, at: clock.start)

        // Assert
        #expect(keptPublished == .app(AppAttention(window: .keyAndVisible, session: .active, lastInput: .last(later), timeline: .none)))
        #expect(
            tookSystem
                == .app(
                    AppAttention(
                        window: .keyAndVisible, session: .active, lastInput: .last(clock.start + .seconds(150)), timeline: .none)))
        #expect(agent == .none)
    }

    /// Each missing condition on its own (window not key, session inactive, no input ever, agent facts) makes
    /// both predicates false, because a receipt or a suppressed notification needs every condition at once
    /// (PN 1.11.3, C5).
    @Test func nothingIsFocusedOrSeenWhenTheSessionIsInactiveOrTheWindowNotKey() throws {
        // Arrange
        let clock = ManualClock()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let room = try RoomId("!room:example.org")
        let row = VisibleRowFact(
            event: EventKey(room: room, event: try EventId("$event")), visibleSince: clock.start, authorship: .otherUser)
        let timeline = TimelineView.showing(VisibleTimeline(account: account, room: room, thread: .main, liveEdge: .visible, rows: [row]))
        let variants: [AttentionFacts] = [
            .app(AppAttention(window: .notAttended, session: .active, lastInput: .last(clock.start), timeline: timeline)),
            .app(AppAttention(window: .keyAndVisible, session: .inactive, lastInput: .last(clock.start), timeline: timeline)),
            .app(AppAttention(window: .keyAndVisible, session: .active, lastInput: .none, timeline: timeline)),
            .none,
        ]
        let at = clock.start + .seconds(2)

        // Act
        let results = variants.map { facts in
            [facts.isSeen(row: row, at: at), facts.isFocused(account: account, room: room, thread: .main, at: at)]
        }

        // Assert
        #expect(results == Array(repeating: [false, false], count: 4))
    }
}
