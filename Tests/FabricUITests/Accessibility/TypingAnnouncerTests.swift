import AppKit
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestTime
import FabricUI
import Testing

/// `TypingAnnouncer` on a manual clock (DESIGN.md 3.10, 3.32.6): who is typing in the focused conversation is announced
/// at low priority, at most once every 5 s, only while VoiceOver runs and the conversation has keyboard focus. A test
/// reads a deferred announcement once its sleeper woke and the announcer's timer task returned (`settled()`).
@MainActor
struct TypingAnnouncerTests {
    /// The line while Ava types.
    static let ava = "Ava is typing…"
    /// The line once Ben types beside her.
    static let both = "Ava and Ben are typing…"

    @Test func aNewSessionAfterSilenceAnnouncesTheSamePersonOnce() async {
        // Arrange
        let fixture = TypingFixture()
        // Act
        fixture.announcer.typingChanged(Self.ava, from: fixture.source)
        fixture.announcer.typingChanged(nil, from: fixture.source)
        await fixture.time.advance(by: .seconds(60))
        fixture.announcer.typingChanged(nil, from: fixture.source)
        fixture.announcer.typingChanged(Self.ava, from: fixture.source)
        fixture.announcer.typingChanged(Self.ava, from: fixture.source)
        // Assert
        #expect(fixture.poster.announcements == [Self.ava, Self.ava])
    }

    /// Two typers starting 1 s apart give one announcement at once, and the next 5 s after it, naming both: the change
    /// at 1 s waits for the interval; nothing is announced when the line goes, and a line read as the last one was is not
    /// said again.
    @Test func typingAnnouncementIsLimited() async throws {
        // Arrange
        let fixture = TypingFixture()
        let start = fixture.clock.now()

        // Act
        fixture.announcer.typingChanged(Self.ava, from: fixture.source)
        await fixture.time.advance(by: .seconds(1))
        fixture.announcer.typingChanged(Self.both, from: fixture.source)
        let atOneSecond = fixture.poster.announcements.count
        await fixture.time.advance(by: .seconds(4))
        try #require(fixture.time.sleeperCount == 0, "the deferred announcement woke at the end of its interval")
        await fixture.announcer.settled()
        fixture.announcer.typingChanged(Self.both, from: fixture.source)
        await fixture.time.advance(by: .seconds(10))
        fixture.announcer.typingChanged(nil, from: fixture.source)

        // Assert
        #expect(atOneSecond == 1)
        #expect(fixture.poster.announcements == [Self.ava, Self.both])
        #expect(fixture.poster.announcedAt.map { $0 - start } == [.zero, .seconds(5)])
        #expect(fixture.poster.priorities == [.low, .low])
    }

    /// A line that changes within the interval and goes before it ends is never announced: nobody types when the
    /// deferred announcement's time comes.
    @Test func lineThatGoesWithinTheIntervalIsNotAnnounced() async throws {
        // Arrange
        let fixture = TypingFixture()
        fixture.announcer.typingChanged(Self.ava, from: fixture.source)
        await fixture.time.advance(by: .seconds(1))

        // Act
        fixture.announcer.typingChanged(Self.both, from: fixture.source)
        await fixture.time.advance(by: .seconds(1))
        fixture.announcer.typingChanged(nil, from: fixture.source)
        await fixture.time.advance(by: .seconds(3))
        await fixture.announcer.settled()

        // Assert
        #expect(fixture.poster.announcements == [Self.ava])
    }

    /// Without VoiceOver, or while focus is outside the conversation (in the list, the rail), nothing is announced; once
    /// the conversation has focus again the line is announced at its next change.
    @Test func typingIsAnnouncedOnlyWithVoiceOverAndFocusInTheConversation() async throws {
        // Arrange
        let silent = TypingFixture(voiceOver: false)
        let unfocused = TypingFixture()
        unfocused.focus.inConversation = false

        // Act
        silent.announcer.typingChanged(Self.ava, from: silent.source)
        unfocused.announcer.typingChanged(Self.ava, from: unfocused.source)
        let whileUnfocused = unfocused.poster.announcements
        unfocused.focus.inConversation = true
        unfocused.announcer.typingChanged(Self.both, from: unfocused.source)

        // Assert
        #expect(silent.poster.announcements.isEmpty)
        #expect(whileUnfocused.isEmpty)
        #expect(unfocused.poster.announcements == [Self.both])
    }
}

/// Whether the conversation has focus, as a test sets it.
@MainActor
final class ScriptedConversationFocus {
    /// Whether focus is in the conversation.
    var inConversation = true
}

/// A typing announcer on a manual clock, recording what it says.
@MainActor
private struct TypingFixture {
    /// The time the interval runs on.
    let time = ManualTimeSource()
    /// Its continuous clock.
    let clock: TimeSourceInstantClock
    /// The recorded announcements, stamped with `clock`.
    let poster = RecordingPoster()
    /// The view announcements are posted from.
    let source = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    /// Whether the conversation has focus.
    let focus = ScriptedConversationFocus()
    /// The announcer under test.
    let announcer: TypingAnnouncer

    /// A fixture at the clock's start, with VoiceOver running unless `voiceOver` is false.
    init(voiceOver: Bool = true) {
        clock = TimeSourceInstantClock(time.timeSource)
        let focus = focus
        announcer = TypingAnnouncer(clock: clock, screenReader: SwitchedScreenReader(running: voiceOver), poster: poster) { focus.inConversation }
        let clock = clock
        poster.stamp = { clock.now() }
    }
}
