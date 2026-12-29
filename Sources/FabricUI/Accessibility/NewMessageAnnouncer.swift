package import AppKit
internal import FabricCore
package import FabricPresentation
package import FabricRuntime
internal import FabricStrings

/// Announces new messages in the focused room to VoiceOver (ES 1.8.9, C102): only while VoiceOver runs, at most one
/// announcement every 5 s, and a burst as one count ("3 new messages from Alice"), so a flood of messages never
/// floods the screen reader.
///
/// The first message after a quiet period is announced at once. Messages arriving within 5 s of the last
/// announcement are counted and announced together when the 5 s have passed, so every message is accounted for in
/// exactly one announcement and no announcement follows another within the limit.
///
/// ```swift
/// let announcer = NewMessageAnnouncer(clock: TimeSourceInstantClock(time), screenReader: SystemScreenReaderStatus(), poster: poster)
/// announcer.messagesArrived([.named(alice)], from: tableView)
/// ```
package final class NewMessageAnnouncer {
    /// The shortest interval between two announcements.
    package static let interval: Duration = .seconds(5)

    /// The clock the interval is measured on.
    private let clock: any InstantClock
    /// Whether VoiceOver runs.
    private let screenReader: any ScreenReaderStatus
    var screenReaderRunning: Bool { screenReader.state == .running }
    /// Where announcements go.
    private let poster: any AccessibilityPosting
    /// The deferred announcement's timer.
    private let tasks = ModelTasks()
    /// A mixed burst speaks just its count, so no sender list is needed.
    private var pending = 0
    private var sender: SenderLabel?
    private var last: ContinuousClock.Instant?
    private var deferred: ModelTask?
    private weak var source: NSView?

    /// An announcer timed by `clock`, posting to `poster` while `screenReader` reports VoiceOver running.
    package init(clock: any InstantClock, screenReader: any ScreenReaderStatus, poster: any AccessibilityPosting) {
        self.clock = clock
        self.screenReader = screenReader
        self.poster = poster
    }

    /// Account and conversation switches must not announce a previous conversation's senders.
    func reset() {
        deferred?.cancel()
        deferred = nil
        pending = 0
        sender = nil
        source = nil
    }

    package func messagesArrived(_ senders: [SenderLabel], from source: NSView) {
        guard !senders.isEmpty, screenReaderRunning else { return }
        self.source = source
        if pending == 0 { sender = senders.first }
        if let sender, senders.contains(where: { $0 != sender }) { self.sender = nil }
        pending += senders.count

        let now = clock.now()
        guard let last, now - last < Self.interval else {
            deferred?.cancel()
            announcePending()
            return
        }
        guard deferred == nil else { return }
        let deadline = last + Self.interval
        deferred = tasks.spawnCancellable { [weak self, clock] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.announcePending()
        }
    }

    /// Returns once the deferred announcement scheduled now, if any, has been made (or its timer was cancelled with
    /// the announcer), at once when none is scheduled. A test moves its clock past the interval and awaits this, then
    /// reads what was announced: an announcer whose timer woke and announced nothing fails the assertion at once
    /// instead of leaving the test waiting for an announcement that never comes.
    package func settled() async {
        await tasks.settled()
    }

    private func announcePending() {
        deferred = nil
        defer {
            pending = 0
            sender = nil
            source = nil
        }
        guard let source, pending > 0, screenReaderRunning else { return }
        let text: String
        if let sender {
            let name = SenderText.text(of: sender)
            text = pending == 1 ? L10n.announceNewMessage(sender: name) : L10n.announceNewMessagesFrom(sender: name, count: pending)
        } else {
            text = L10n.announceNewMessages(count: pending)
        }
        last = clock.now()
        poster.announce(text, priority: .medium, from: source)
    }
}
