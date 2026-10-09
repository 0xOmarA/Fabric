import FabricCore
import FabricRuntime
import Synchronization

/// Attention facts of one visible timeline, built relative to a reference instant.
struct AttentionScene {
    /// The account.
    static let account = try! AccountKey("00112233445566778899aabbccddeeff")
    /// The room.
    static let room = try! RoomId("!room:example.org")

    /// The reference instant ("now" of the scene).
    let now: ContinuousClock.Instant

    /// A row of `event` visible since `seconds` before now.
    func row(_ event: String, visibleFor seconds: Double, by authorship: Authorship = .otherUser) -> VisibleRowFact {
        VisibleRowFact(event: EventKey(room: Self.room, event: try! EventId(event)), visibleSince: now - .seconds(seconds), authorship: authorship)
    }

    /// The facts of a key, active window showing `rows` of `room` in `thread`, with the last input `inputAgo` seconds
    /// before now.
    func facts(
        rows: [VisibleRowFact], room: RoomId = Self.room, thread: ThreadSelection = .main, inputAgo: Double = 1,
        window: WindowAttention = .keyAndVisible, session: SessionAttention = .active
    ) -> AttentionFacts {
        .app(
            AppAttention(
                window: window, session: session, lastInput: .last(now - .seconds(inputAgo)),
                timeline: .showing(VisibleTimeline(account: Self.account, room: room, thread: thread, liveEdge: .visible, rows: rows))))
    }

    /// The facts of a key, active window showing no timeline.
    func noTimeline() -> AttentionFacts {
        .app(AppAttention(window: .keyAndVisible, session: .active, lastInput: .last(now - .seconds(1)), timeline: .none))
    }
}

/// System-wide input idle time the test sets.
final class SettableIdle: InputIdleSource {
    /// The idle time.
    private let idle: Mutex<Duration>

    /// A source answering `initial`.
    init(_ initial: Duration) {
        idle = Mutex(initial)
    }

    /// The idle time now.
    func idleNow() -> Duration {
        idle.withLock { $0 }
    }

    /// Sets the idle time (input happened elsewhere in the session).
    func set(_ duration: Duration) {
        idle.withLock { $0 = duration }
    }
}

/// The receipt decisions a driver made, in order.
final class RecordingReceiptSink: ReceiptSink {
    /// Every decision.
    private let decisions = Mutex<[GateDecision]>([])
    /// Woken by each decision.
    private let arrived = WakeSignal()

    /// An empty sink.
    init() {}

    /// Records one decision.
    func gateDecided(_ decision: GateDecision) async {
        decisions.withLock { $0.append(decision) }
        arrived.notify()
    }

    /// The decisions so far.
    var recorded: [GateDecision] {
        decisions.withLock { $0 }
    }

    /// Returns the decisions once at least `count` were made.
    func waitFor(_ count: Int) async -> [GateDecision] {
        while recorded.count < count {
            let generation = arrived.generation
            if recorded.count >= count {
                break
            }
            await arrived.wait(since: generation)
            if Task.isCancelled {
                break
            }
        }
        return recorded
    }
}
