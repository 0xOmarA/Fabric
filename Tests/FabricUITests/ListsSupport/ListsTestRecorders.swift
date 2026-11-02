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
    /// The reading of `stamp` at each announcement, in order; empty while no stamp is set.
    private(set) var announcedAt: [ContinuousClock.Instant] = []
    /// Reads the test's clock when an announcement is made, so a test sees when the announcer spoke rather than when
    /// the test next looked.
    var stamp: (@MainActor () -> ContinuousClock.Instant)?
    /// Tests waiting for a number of announcements.
    private var waiters: [AnnouncementWaiter] = []

    /// A recorder with nothing posted.
    init() {}

    /// Suspends until at least `count` announcements were made.
    func untilAnnouncements(_ count: Int) async {
        guard announcements.count < count else {
            return
        }
        await withCheckedContinuation { waiters.append(AnnouncementWaiter(count: count, continuation: $0)) }
    }

    /// Records a notification.
    func post(_ notification: NSAccessibility.Notification, for element: any NSAccessibilityElementProtocol) {
        posts.append(PostedNotification(notification: notification, element: element))
    }

    /// Records an announcement and wakes tests waiting for it.
    func announce(_ text: String, from element: any NSAccessibilityElementProtocol) {
        announcements.append(text)
        if let stamp {
            announcedAt.append(stamp())
        }
        let due = waiters.filter { $0.count <= announcements.count }
        waiters.removeAll { $0.count <= announcements.count }
        for waiter in due {
            waiter.continuation.resume()
        }
    }
}

/// A test waiting for announcements.
struct AnnouncementWaiter {
    /// How many it waits for.
    let count: Int
    /// What wakes it.
    let continuation: CheckedContinuation<Void, Never>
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

    /// Links are not followed in tests.
    func open(_ target: RegionTarget, in timeline: TimelineKey) {}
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
