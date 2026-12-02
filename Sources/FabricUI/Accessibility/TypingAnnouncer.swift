package import AppKit
internal import FabricPresentation
package import FabricRuntime

/// Announces who is typing in the focused conversation to VoiceOver (DESIGN.md 3.32.6, 3.10): at low priority, only
/// while VoiceOver runs and the conversation has keyboard focus, at most once every 5 s.
///
/// The first line after a quiet interval is announced at once. A change within 5 s of the last announcement (a second
/// person starting to type) waits until the 5 s have passed, and then the line as it is then is announced once, unless
/// it reads as the last one did or nobody types any more: two people starting a second apart give one announcement, and
/// the next comes 5 s later. Nobody typing is never announced.
///
/// ```swift
/// let typing = TypingAnnouncer(clock: clock, screenReader: SystemScreenReaderStatus(), poster: poster) { window.conversationHasFocus }
/// typing.typingChanged(TypingLine.text(of: members), from: strip)
/// ```
package final class TypingAnnouncer {
    /// The shortest interval between two announcements.
    package static let interval: Duration = .seconds(5)

    /// The clock the interval is measured on.
    private let clock: any InstantClock
    /// Whether VoiceOver runs.
    private let screenReader: any ScreenReaderStatus
    /// Where announcements go.
    private let poster: any AccessibilityPosting
    /// Whether the conversation the line belongs to has keyboard focus now.
    private let focused: @MainActor () -> Bool
    /// The deferred announcement's timer.
    private let tasks = ModelTasks()
    /// The line now, nil while nobody types.
    private var line: String?
    /// The line announced last.
    private var announcedLine: String?
    /// When the last announcement was made.
    private var last: ContinuousClock.Instant?
    /// The first silent update after the prior typing session.
    private var silentSince: ContinuousClock.Instant?
    /// Whether a deferred announcement is scheduled.
    private var deferred = false
    /// The element announcements are posted from.
    private weak var source: NSView?
    /// The lines announced, in order (tests and diagnostics).
    package private(set) var announced: [String] = []

    /// An announcer timed by `clock`, posting to `poster` while `screenReader` reports VoiceOver running and `focused`
    /// says the conversation has keyboard focus.
    package init(clock: any InstantClock, screenReader: any ScreenReaderStatus, poster: any AccessibilityPosting, focused: @escaping @MainActor () -> Bool) {
        self.clock = clock
        self.screenReader = screenReader
        self.poster = poster
        self.focused = focused
    }

    /// The typing line of the shown conversation changed to `line` (nil: nobody types), drawn in `source`.
    package func typingChanged(_ line: String?, from source: NSView) {
        let now = clock.now()
        if line == nil, self.line != nil { silentSince = now }
        if line != nil {
            if let silentSince, now - silentSince >= Self.interval { announcedLine = nil }
            silentSince = nil
        }
        self.line = line
        self.source = source
        guard line != nil, line != announcedLine else {
            return
        }
        if let last, now - last < Self.interval {
            scheduleDeferred(at: last + Self.interval)
        } else {
            announce(at: now)
        }
    }

    /// The conversation shown changed: its typing is not the next one's, so nothing deferred is said and the next
    /// conversation's first line is announced as new.
    package func reset() {
        line = nil
        announcedLine = nil
        silentSince = nil
    }

    /// Returns once the deferred announcement scheduled now, if any, has been made or its timer cancelled; at once when
    /// none is scheduled. A test moves its clock past the interval and awaits this.
    package func settled() async {
        await tasks.settled()
    }

    /// Announces the line now when VoiceOver runs and the conversation has focus, starting a new interval.
    private func announce(at now: ContinuousClock.Instant) {
        guard let line, line != announcedLine, case .running = screenReader.state, focused(), let source else {
            return
        }
        announcedLine = line
        last = now
        announced.append(line)
        poster.announce(line, priority: .low, from: source)
    }

    /// Announces the line at `instant`, unless an announcement is already scheduled.
    private func scheduleDeferred(at instant: ContinuousClock.Instant) {
        guard !deferred else {
            return
        }
        deferred = true
        let clock = clock
        tasks.spawn { [weak self] in
            do {
                try await clock.sleep(until: instant)
            } catch {
                return
            }
            self?.deferredFired()
        }
    }

    /// The deferred announcement's time came.
    private func deferredFired() {
        deferred = false
        announce(at: clock.now())
    }
}
