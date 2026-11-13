import FabricCore
import FabricPlatform
import FabricRuntime
import FabricTestTime
import FabricUI
import Testing

/// The window's attention publisher over a test copy's stand-in (`FABRIC_SUITE_ATTENTION`): the facts it publishes are
/// the stand-in's whatever the window tracker reports, each switch is published at the next frame with no report from
/// the window, and a row on screen while nobody attended counts as visible only from the switch back to attended.
@MainActor
struct AttentionStandInTests {
    /// The account.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The room shown.
    static let room = try! RoomId("!shown:example.org")
    /// Bob's message on screen.
    static let message = EventKey(room: room, event: try! EventId("$bob"))

    /// Started attended with the window never reported key, the publisher publishes a key, visible window in an active
    /// session; switched to idle it publishes a window nobody attends and no input, though the window then reports itself
    /// key and visible and input reached it; switched back it publishes the window attended again, with the row's dwell
    /// starting at the switch.
    @Test func eachSwitchPublishesTheStandInsFacts() async {
        // Arrange
        let time = ManualTimeSource()
        let clock = TimeSourceInstantClock(time.timeSource)
        let frames = GalleryFrames()
        let sink = RecordingAttentionSink()
        let standIn = SuiteAttention(.attended)
        let publisher = AttentionPublisher(scheduler: frames, clock: clock, sink: sink, reading: .standIn(standIn))
        let shownAt = clock.now()
        publisher.timelineChanged(
            .showing(
                VisibleTimeline(
                    account: Self.account, room: Self.room, thread: .main, liveEdge: .visible,
                    rows: [VisibleRowFact(event: Self.message, visibleSince: shownAt, authorship: .otherUser)])))
        frames.tick()
        let attended = sink.published.last
        await time.advance(by: .seconds(5))

        // Act
        standIn.set(.idle)
        frames.tick()
        publisher.windowChanged(.keyAndVisible)
        publisher.recordInput()
        frames.tick()
        let idle = sink.published.last
        await time.advance(by: .seconds(5))
        let returnedAt = clock.now()
        standIn.set(.attended)
        frames.tick()
        let back = sink.published.last

        // Assert
        #expect(Self.window(attended) == PublishedWindow(window: .keyAndVisible, session: .active, input: InputHistory.none))
        #expect(Self.rows(attended) == [shownAt])
        #expect(Self.window(idle) == PublishedWindow(window: .notAttended, session: .active, input: InputHistory.none))
        #expect(Self.window(back)?.window == .keyAndVisible)
        #expect(Self.rows(back) == [returnedAt])
        #expect(publisher.windowState == .keyAndVisible)
    }

    /// The window, session and input of `facts`.
    static func window(_ facts: AttentionFacts?) -> PublishedWindow? {
        guard case .app(let app) = facts else {
            return nil
        }
        return PublishedWindow(window: app.window, session: app.session, input: app.lastInput)
    }

    /// The instants since which the conversation's rows are visible in `facts`.
    static func rows(_ facts: AttentionFacts?) -> [ContinuousClock.Instant] {
        guard case .app(let app) = facts, case .showing(let timeline) = app.timeline else {
            return []
        }
        return timeline.rows.map(\.visibleSince)
    }
}

/// The window, session and input facts of a publication.
struct PublishedWindow: Equatable {
    /// The window's attention.
    let window: WindowAttention
    /// The session's.
    let session: SessionAttention
    /// The last input in the window.
    let input: InputHistory
}
