import AppKit
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestTime
import FabricUI
import Testing

/// `NewMessageAnnouncer` on a manual clock (ES 1.8.9, C102): the first message after a quiet period is announced at
/// once, messages within 5 s of an announcement are counted and announced together exactly when the 5 s have passed,
/// and every message is in exactly one announcement. A test reads a deferred announcement once its sleeper woke and the
/// announcer's timer task has returned (`settled()`), so an announcer that schedules it later, or wakes and announces
/// nothing, fails at once instead of waiting.
@MainActor
struct NewMessageAnnouncerTests {
    /// Alice as the timeline names her.
    static let alice = SenderLabel.named(UserText("Alice"))
    /// Bob as the timeline names him.
    static let bob = SenderLabel.named(UserText("Bob"))

    /// One hundred single messages 100 ms apart: one announcement at the first, then one 5 s after it counting the
    /// next 49, then one 5 s after that counting the last 50, stamped when the announcer made them. The deferred
    /// announcement runs on the main actor once its deadline passed, so the message that arrives at that same instant
    /// is delivered after it, as a later sync commit would be.
    @Test func floodOfSingleMessagesIsAnnouncedOncePerIntervalAndCountsEveryMessage() async throws {
        // Arrange
        let fixture = AnnouncerFixture()
        let start = fixture.clock.now()

        // Act
        for index in 0..<100 {
            await fixture.time.advance(by: .milliseconds(100))
            if index == 50 {
                try #require(fixture.time.sleeperCount == 0, "the deferred announcement woke at the end of its interval")
                await fixture.announcer.settled()
            }
            fixture.announcer.messagesArrived([NewMessage(sender: Self.alice)], from: fixture.source)
        }
        let beforeTheLastFlush = fixture.poster.announcements.count
        await fixture.time.advance(by: .milliseconds(100))
        try #require(fixture.time.sleeperCount == 0, "the last deferred announcement woke at the end of its interval")
        await fixture.announcer.settled()

        // Assert
        #expect(beforeTheLastFlush == 2)
        #expect(fixture.announcer.announcedCounts == [1, 49, 50])
        #expect(fixture.poster.announcedAt.map { $0 - start } == [.milliseconds(100), .milliseconds(5_100), .milliseconds(10_100)])
        #expect(fixture.poster.announcements[0] == "New message from \u{2068}Alice\u{2069}")
        #expect(fixture.time.sleeperCount == 0)
    }

    /// A message exactly 5 s after an announcement is announced at once, and so is the first after a quiet period.
    @Test func messageAtTheEndOfTheIntervalOrAfterAQuietPeriodIsAnnouncedAtOnce() async {
        // Arrange
        let fixture = AnnouncerFixture()
        let start = fixture.clock.now()

        // Act
        fixture.announcer.messagesArrived([NewMessage(sender: Self.alice)], from: fixture.source)
        await fixture.time.advance(by: NewMessageAnnouncer.interval)
        fixture.announcer.messagesArrived([NewMessage(sender: Self.alice)], from: fixture.source)
        await fixture.time.advance(by: .seconds(60))
        fixture.announcer.messagesArrived([NewMessage(sender: Self.alice)], from: fixture.source)

        // Assert
        #expect(fixture.announcer.announcedCounts == [1, 1, 1])
        #expect(fixture.poster.announcedAt.map { $0 - start } == [.zero, .seconds(5), .seconds(65)])
        #expect(fixture.time.sleeperCount == 0)
    }

    /// A burst from two senders within the interval is one announcement naming the count, not a sender.
    @Test func burstFromTwoSendersIsAnnouncedAsOneCount() async throws {
        // Arrange
        let fixture = AnnouncerFixture()
        fixture.announcer.messagesArrived([NewMessage(sender: Self.bob)], from: fixture.source)
        await fixture.time.advance(by: .seconds(1))

        // Act
        fixture.announcer.messagesArrived([NewMessage(sender: Self.alice), NewMessage(sender: Self.bob)], from: fixture.source)
        await fixture.time.clock(of: .continuous).sleepers(atLeast: 1)
        let sleepersWhileDeferred = fixture.time.sleeperCount
        let announcedWhileDeferred = fixture.poster.announcements.count
        await fixture.time.advance(by: .seconds(4))
        try #require(fixture.time.sleeperCount == 0, "the deferred announcement woke at the end of its interval")
        await fixture.announcer.settled()

        // Assert
        #expect(sleepersWhileDeferred == 1)
        #expect(announcedWhileDeferred == 1)
        #expect(fixture.announcer.announcedCounts == [1, 2])
        #expect(fixture.poster.announcements == ["New message from \u{2068}Bob\u{2069}", "2 new messages"])
    }
}

/// An announcer over a manual clock, a recording poster and a running screen reader, posting from a plain view.
@MainActor
private struct AnnouncerFixture {
    /// The time the announcer's interval runs on.
    let time = ManualTimeSource()
    /// Its continuous clock as the announcer reads it.
    let clock: TimeSourceInstantClock
    /// The recorded announcements, stamped with `clock`.
    let poster = RecordingPoster()
    /// The view announcements are posted from.
    let source = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    /// The announcer under test.
    let announcer: NewMessageAnnouncer

    /// A fixture at the clock's start.
    init() {
        clock = TimeSourceInstantClock(time.timeSource)
        announcer = NewMessageAnnouncer(clock: clock, screenReader: RunningScreenReader(), poster: poster)
        let clock = clock
        poster.stamp = { clock.now() }
    }
}
