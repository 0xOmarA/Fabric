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
/// announcer.messagesArrived([NewMessage(sender: .named(alice))], from: tableView)
/// ```
package final class NewMessageAnnouncer {
    /// The shortest interval between two announcements.
    package static let interval: Duration = .seconds(5)

    /// The clock the interval is measured on.
    private let clock: any InstantClock
    /// Whether VoiceOver runs.
    private let screenReader: any ScreenReaderStatus
    /// Where announcements go.
    private let poster: any AccessibilityPosting
    /// The deferred announcement's timer.
    private let tasks = ModelTasks()
    /// Messages counted since the last announcement.
    private var pending = PendingMessages()
    /// When the last announcement was made.
    private var last = LastAnnouncement.never
    /// Whether a deferred announcement is scheduled.
    private var deferred = DeferredAnnouncement.none
    /// The element announcements are posted from.
    private weak var source: NSView?
    /// How many messages each announcement covered, in order (tests and diagnostics).
    package private(set) var announcedCounts: [Int] = []

    /// An announcer timed by `clock`, posting to `poster` while `screenReader` reports VoiceOver running.
    package init(clock: any InstantClock, screenReader: any ScreenReaderStatus, poster: any AccessibilityPosting) {
        self.clock = clock
        self.screenReader = screenReader
        self.poster = poster
    }

    /// New messages from other people arrived at the live end of the focused room, shown by `source`.
    package func messagesArrived(_ messages: [NewMessage], from source: NSView) {
        guard !messages.isEmpty, case .running = screenReader.state else {
            return
        }
        self.source = source
        pending.add(messages)
        let now = clock.now()
        switch last {
        case .at(let instant) where now - instant < Self.interval:
            scheduleDeferred(at: instant + Self.interval)
        case .never, .at:
            announcePending(at: now)
        }
    }

    /// Returns once the deferred announcement scheduled now, if any, has been made (or its timer was cancelled with
    /// the announcer), at once when none is scheduled. A test moves its clock past the interval and awaits this, then
    /// reads what was announced: an announcer whose timer woke and announced nothing fails the assertion at once
    /// instead of leaving the test waiting for an announcement that never comes.
    package func settled() async {
        await tasks.settled()
    }

    /// Announces what is pending now and starts a new interval.
    private func announcePending(at now: ContinuousClock.Instant) {
        guard let text = pending.announcement(), let source else {
            return
        }
        announcedCounts.append(pending.total)
        pending = PendingMessages()
        last = .at(now)
        poster.announce(text, priority: .medium, from: source)
    }

    /// Announces the pending messages at `instant`, unless an announcement is already scheduled.
    private func scheduleDeferred(at instant: ContinuousClock.Instant) {
        guard case .none = deferred else {
            return
        }
        deferred = .scheduled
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
        deferred = .none
        announcePending(at: clock.now())
    }
}

/// One new message as an announcement counts it.
nonisolated package struct NewMessage: Sendable, Equatable {
    /// Its sender as the timeline shows them.
    package let sender: SenderLabel

    /// A message from `sender`.
    package init(sender: SenderLabel) {
        self.sender = sender
    }
}

/// Messages counted since the last announcement: the senders in arrival order with their counts.
nonisolated private struct PendingMessages {
    /// Each sender once, in the order of their first message.
    private var senders: [SenderLabel] = []
    /// Messages per sender.
    private var counts: [SenderLabel: Int] = [:]

    /// Counts `messages`.
    mutating func add(_ messages: [NewMessage]) {
        for message in messages {
            if counts[message.sender] == nil {
                senders.append(message.sender)
            }
            counts[message.sender, default: 0] += 1
        }
    }

    /// The messages counted.
    var total: Int {
        counts.values.reduce(0, +)
    }

    /// The text announcing the counted messages; nil when none is counted.
    func announcement() -> String? {
        guard total > 0, let first = senders.first else {
            return nil
        }
        guard senders.count == 1 else {
            return L10n.announceNewMessages(count: total)
        }
        let name = SenderText.text(of: first)
        return total == 1 ? L10n.announceNewMessage(sender: name) : L10n.announceNewMessagesFrom(sender: name, count: total)
    }
}

/// When the last announcement was made.
nonisolated private enum LastAnnouncement {
    /// None yet.
    case never
    /// At this instant.
    case at(ContinuousClock.Instant)
}

/// Whether a deferred announcement waits.
nonisolated private enum DeferredAnnouncement {
    /// None.
    case none
    /// One is scheduled.
    case scheduled
}
