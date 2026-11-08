import AppKit
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// The attention facts as the real window, table and publisher produce them, judged by PN's predicates and receipt
/// gate on a stepped clock (ES 1.8.12, 4.1; C5, attack R1-B2).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AttentionThroughTimelineTests {
    /// The room.
    static let room = try! RoomId("!attention:example.org")

    /// A message from Alice at `second` seconds past the fixture's base time.
    static func message(_ id: String, at second: Int64) -> ListsMessage {
        ListsMessage(id, in: room, body: "message \(id)", at: 1_700_000_100_000 + second * 1_000)
    }

    /// The room is shown and the user stops giving input; the test idle source grows with the clock. Rows visible
    /// at the start are receipted 1 s later; a row inserted at 100 s is receipted at 101 s with no further frame or
    /// publication; past 120 s a newly visible row is never receipted; and the writer's focus predicate holds at
    /// 299 s and fails at 301 s, again with no event, frame or publication in between. The driver runs as a tracked task
    /// of the test's time, as its own documentation asks: every advance then waits until its sleep is parked again, so
    /// no sleeper of it arrives while the clock moves and none is passed without waking.
    @Test func idleUserIsNotFocusedThroughRealPublisher() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Attention", members: [ListsStore.alice])
        try await store.sync([Self.message("$a0", at: 0), Self.message("$a1", at: 1), Self.message("$a2", at: 2)])
        let time = ManualTimeSource()
        let clock = TimeSourceInstantClock(time.timeSource)
        let idle = SteppedIdle(clock: clock)
        let writerSource = AttentionSource(idle: idle, time: time.timeSource)
        let recorder = DecisionRecorder(clock: clock)
        let driver = ReceiptGateDriver(idle: idle, clock: clock, sink: recorder)
        let window = TimelineWindow(store: store, time: time, sink: AttentionFanOut([writerSource, driver]))
        let start = clock.now()
        _ = await window.show(Self.room)
        window.publisher.windowChanged(.keyAndVisible)
        window.publisher.recordInput()
        await window.run { window.publisher.publications >= 1 && window.scheduler.state == .paused }
        let driving = time.activity.root("receiptGate.driver") { await driver.run() }

        // Act
        await time.advance(by: .seconds(1))
        await recorder.evaluation(atOrAfter: start + .seconds(1))
        await time.advance(by: .seconds(99))
        try await store.sync([Self.message("$late1", at: 100)])
        await window.run { window.timeline.displayed.contains { $0.id == .item(.event(try! EventId("$late1"))) } && window.scheduler.state == .paused }
        let framesBeforeDwell = window.scheduler.statistics.frames
        let publicationsBeforeDwell = window.publisher.publications
        await time.advance(by: .seconds(1))
        await recorder.evaluation(atOrAfter: start + .seconds(101))
        let framesAfterDwell = window.scheduler.statistics.frames
        let publicationsAfterDwell = window.publisher.publications
        await time.advance(by: .seconds(24))
        try await store.sync([Self.message("$late2", at: 125)])
        await window.run { window.timeline.displayed.contains { $0.id == .item(.event(try! EventId("$late2"))) } && window.scheduler.state == .paused }
        await time.advance(by: .seconds(10))
        await recorder.evaluation(atOrAfter: start + .seconds(130))
        let framesBeforeFocusCheck = window.scheduler.statistics.frames
        let publicationsBeforeFocusCheck = window.publisher.publications
        await time.advance(by: .seconds(164))
        let focusedAt299 = writerSource.refreshed(at: clock.now()).isFocused(account: ListsStore.account, room: Self.room, thread: .main, at: clock.now())
        await time.advance(by: .seconds(2))
        let focusedAt301 = writerSource.refreshed(at: clock.now()).isFocused(account: ListsStore.account, room: Self.room, thread: .main, at: clock.now())
        let framesAfterFocusCheck = window.scheduler.statistics.frames
        let publicationsAfterFocusCheck = window.publisher.publications
        driving.cancel()
        await driving.value
        let receipts = recorder.decisions.flatMap { stamped in stamped.decision.receipts.map { ReceiptAt(event: $0.event.event, at: stamped.at - start) } }

        // Assert
        #expect(receipts == [
            ReceiptAt(event: try EventId("$a2"), at: .seconds(1)),
            ReceiptAt(event: try EventId("$late1"), at: .seconds(101)),
        ])
        #expect(framesAfterDwell == framesBeforeDwell)
        #expect(publicationsAfterDwell == publicationsBeforeDwell)
        #expect(recorder.decisions.contains { $0.at - start >= .seconds(130) })
        #expect(focusedAt299)
        #expect(!focusedAt301)
        #expect(framesAfterFocusCheck == framesBeforeFocusCheck)
        #expect(publicationsAfterFocusCheck == publicationsBeforeFocusCheck)
        window.close()
        await store.release()
    }

    /// Reading without input in Fabric: three minutes after the last input in Fabric's window, while the system idle
    /// source shows input elsewhere in the session within five minutes, the open room at its live edge is still
    /// focused, and the publisher published nothing new for it.
    @Test func readingWithoutFabricInputStaysFocusedWhileTheSessionHasInput() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Reading", members: [ListsStore.alice])
        try await store.sync([Self.message("$r0", at: 0)])
        let time = ManualTimeSource()
        let clock = TimeSourceInstantClock(time.timeSource)
        let idle = SteppedIdle(clock: clock)
        let writerSource = AttentionSource(idle: idle, time: time.timeSource)
        let window = TimelineWindow(store: store, time: time, sink: writerSource)
        _ = await window.show(Self.room)
        window.publisher.windowChanged(.keyAndVisible)
        window.publisher.recordInput()
        await window.run { window.publisher.publications >= 1 && window.scheduler.state == .paused }
        let publications = window.publisher.publications

        // Act
        await time.advance(by: .seconds(170))
        idle.inputNow()
        await time.advance(by: .seconds(10))
        let refreshed = writerSource.refreshed(at: clock.now())
        let focused = refreshed.isFocused(account: ListsStore.account, room: Self.room, thread: .main, at: clock.now())

        // Assert
        #expect(focused)
        #expect(window.publisher.publications == publications)
        window.close()
        await store.release()
    }

    /// A row that was on screen while the window was covered counts as visible only from the moment the window is
    /// attended again, so it needs a full second in front of the user before it can be receipted (C5).
    @Test func rowShownWhileWindowWasCoveredCountsFromWhenAttentionReturned() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Covered", members: [ListsStore.alice])
        try await store.sync([Self.message("$c0", at: 0)])
        let time = ManualTimeSource()
        let clock = TimeSourceInstantClock(time.timeSource)
        let sink = RecordingAttentionSink()
        let window = TimelineWindow(store: store, time: time, sink: sink)
        _ = await window.show(Self.room)
        window.publisher.recordInput()
        await window.run { window.publisher.publications >= 1 && window.scheduler.state == .paused }
        let shownAt = clock.now()

        // Act
        await time.advance(by: .seconds(30))
        window.publisher.windowChanged(.keyAndVisible)
        await window.run { window.scheduler.state == .paused }
        let attendedAt = clock.now()
        let rows: [VisibleRowFact] =
            if case .app(let app)? = sink.published.last, case .showing(let timeline) = app.timeline { timeline.rows } else { [] }

        // Assert
        #expect(attendedAt - shownAt == .seconds(30))
        #expect(!rows.isEmpty)
        #expect(rows.allSatisfy { $0.visibleSince == attendedAt })
        window.close()
        await store.release()
    }
}

/// A receipt with the time it was decided at, relative to the start of a test.
struct ReceiptAt: Equatable {
    /// The event receipted.
    let event: EventId
    /// When, after the start.
    let at: Duration
}
