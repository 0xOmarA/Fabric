import AppKit
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTextLayout
import FabricUI
import Synchronization

/// Records accessibility posts and announcements instead of sending them to assistive applications.
@MainActor
final class RecordingPoster: AccessibilityPosting {
    /// Each notification posted, with the element it was posted for.
    private(set) var posts: [PostedNotification] = []
    /// Each announcement's text, in order.
    private(set) var announcements: [String] = []
    /// Each announcement's priority, in order.
    private(set) var priorities: [VoiceOverPriority] = []
    /// The reading of `stamp` at each announcement, in order; empty while no stamp is set.
    private(set) var announcedAt: [ContinuousClock.Instant] = []
    /// Reads the test's clock when an announcement is made, so a test sees when the announcer spoke rather than when
    /// the test next looked.
    var stamp: (@MainActor () -> ContinuousClock.Instant)?

    /// A recorder with nothing posted.
    init() {}

    /// Records a notification.
    func post(_ notification: NSAccessibility.Notification, for element: any NSAccessibilityElementProtocol) {
        posts.append(PostedNotification(notification: notification, element: element))
    }

    /// Each element the screen reader was moved to, in order.
    private(set) var screenReaderMoves: [any NSAccessibilityElementProtocol] = []

    /// Records a move of the screen reader.
    func moveScreenReader(to element: any NSAccessibilityElementProtocol) {
        screenReaderMoves.append(element)
    }

    /// Records an announcement.
    func announce(_ text: String, priority: VoiceOverPriority, from element: any NSAccessibilityElementProtocol) {
        announcements.append(text)
        priorities.append(priority)
        if let stamp {
            announcedAt.append(stamp())
        }
    }

}

/// One recorded notification.
struct PostedNotification {
    /// The notification.
    let notification: NSAccessibility.Notification
    /// The element it was posted for.
    let element: any NSAccessibilityElementProtocol
}

/// A screen reader that always runs.
@MainActor
final class RunningScreenReader: ScreenReaderStatus {
    /// The status.
    init() {}

    /// VoiceOver runs.
    var state: ScreenReaderState {
        .running
    }
}

/// Records the row actions and link activations the timeline hands to the app.
@MainActor
final class RecordingTimelineActions: TimelineActionHandling {
    /// Each action with the item it was performed on.
    private(set) var performed: [PerformedAction] = []

    /// A recorder with nothing performed.
    init() {}

    /// Records an action.
    func perform(_ action: TimelineRowAction, on item: TimelineItem, in timeline: TimelineKey) {
        performed.append(PerformedAction(action: action, row: item.id))
    }

    /// Each link, pill or profile the timeline asked the app to open, in order; none is followed.
    private(set) var opened: [RegionTarget] = []

    /// Records what was asked to open.
    func open(_ target: RegionTarget, in timeline: TimelineKey) {
        opened.append(target)
    }

    /// Each interaction of a row's reactions, replies bar or reply context, with the row it came from.
    private(set) var interactions: [(interaction: RowInteraction, row: TimelineRowID)] = []

    /// Records an interaction.
    func interact(_ interaction: RowInteraction, on item: TimelineItem, in timeline: TimelineKey, anchor: NSView?) {
        interactions.append((interaction, item.id))
    }

    /// Each conversation the timeline asked the app to mark read, in order.
    private(set) var markedRead: [TimelineKey] = []

    /// Records a Mark as Read.
    func markRead(_ timeline: TimelineKey) {
        markedRead.append(timeline)
    }
}

/// One recorded action.
struct PerformedAction: Equatable {
    /// The action.
    let action: TimelineRowAction
    /// The row it was performed on.
    let row: TimelineRowID
}

/// Records every publication of the attention publisher.
@MainActor
final class RecordingAttentionSink: AttentionSink {
    /// The facts published, in order.
    private(set) var published: [AttentionFacts] = []

    /// A recorder with nothing published.
    init() {}

    /// Records `facts`.
    func publish(_ facts: AttentionFacts) {
        published.append(facts)
    }
}

/// Records every decision of the receipt gate's driver with the stepped instant it was made at, and lets a test wait
/// for the first evaluation at or after an instant.
final class DecisionRecorder: ReceiptSink {
    /// The clock decisions are stamped with.
    private let clock: any InstantClock
    /// The decisions and the waiting tests.
    private let state = Mutex(DecisionState())

    /// A recorder stamping with `clock`.
    init(clock: any InstantClock) {
        self.clock = clock
    }

    /// Every decision so far.
    var decisions: [StampedDecision] {
        state.withLock { $0.decisions }
    }

    /// Records a decision and wakes tests waiting for its instant.
    func gateDecided(_ decision: GateDecision) async {
        let stamped = StampedDecision(at: clock.now(), decision: decision)
        let woken = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.decisions.append(stamped)
            let due = state.waiters.filter { $0.instant <= stamped.at }
            state.waiters.removeAll { $0.instant <= stamped.at }
            return due.map(\.continuation)
        }
        for waiter in woken {
            waiter.resume()
        }
    }

    /// Suspends until a decision made at `instant` or later is recorded.
    func evaluation(atOrAfter instant: ContinuousClock.Instant) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                if state.decisions.contains(where: { $0.at >= instant }) {
                    return true
                }
                state.waiters.append(DecisionWaiter(instant: instant, continuation: continuation))
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }
}

/// A decision with the instant it was made at.
struct StampedDecision: Sendable {
    /// When.
    let at: ContinuousClock.Instant
    /// What.
    let decision: GateDecision
}

/// The recorder's state.
private struct DecisionState {
    /// Decisions so far.
    var decisions: [StampedDecision] = []
    /// Tests waiting.
    var waiters: [DecisionWaiter] = []
}

/// A test waiting for an evaluation.
private struct DecisionWaiter {
    /// The earliest instant it waits for.
    let instant: ContinuousClock.Instant
    /// What wakes it.
    let continuation: CheckedContinuation<Void, Never>
}

/// No outgoing items.
struct ListsNoEchoes: EchoSource {
    /// No items.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        []
    }
}

/// A loader stand-in for timelines whose rows quote no missing event: a fetch stores nothing and answers that the
/// event is not available.
struct ListsNoFetches: EventFetching {
    /// Nothing is fetched.
    func fetch(_ event: EventId, in room: RoomId) async -> EventLoad {
        .unavailable(.ownershipLost)
    }
}

/// A pagination controller stand-in that records demands and answers each at once with "nothing to fill".
final class ListsPagination: PaginationRequesting {
    /// The demands received.
    private let received = Mutex<[PaginationDemand]>([])

    /// A recorder with nothing received.
    init() {}

    /// The demands received, in order.
    var demands: [PaginationDemand] {
        received.withLock { $0 }
    }

    /// Records `demand`.
    func paginate(_ demand: PaginationDemand) async -> PaginationResult {
        received.withLock { $0.append(demand) }
        return .nothingToFill
    }
}

/// The system-wide input idle time as a test drives it: the time since the last input the test recorded, read
/// against the test's clock, so idleness grows with the clock and no real input reaches the test.
final class SteppedIdle: InputIdleSource {
    /// The clock idleness is measured on.
    private let clock: any InstantClock
    /// The last input anywhere in the session.
    private let lastInput: Mutex<ContinuousClock.Instant>

    /// Idleness measured on `clock`, with input at the clock's current instant.
    init(clock: any InstantClock) {
        self.clock = clock
        lastInput = Mutex(clock.now())
    }

    /// Records input elsewhere in the session now.
    func inputNow() {
        let now = clock.now()
        lastInput.withLock { $0 = now }
    }

    /// The time since the last recorded input.
    func idleNow() -> Duration {
        let last = lastInput.withLock { $0 }
        return clock.now() - last
    }
}

/// A screen reader a test turns on and off.
@MainActor
final class SwitchedScreenReader: ScreenReaderStatus {
    /// Whether VoiceOver runs now.
    var state = ScreenReaderState.running

    /// Running, or not running when `running` is false.
    init(running: Bool = true) {
        state = running ? .running : .notRunning
    }
}
