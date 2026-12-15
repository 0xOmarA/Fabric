package import FabricCore
package import FabricStore
package import FabricWork

/// PN's notification gap work as the gap-fill intent sees it (DC 7.4; declared in FabricSync, implemented by
/// FabricNotify over `notify_gap_work`, wired by FabricRuntime; backbone G2, 10.2).
///
/// Keyed by the intent's own ID, so coalescing, which can delete a gap, never strands a fill: the work row of a
/// deleted gap is re-pointed to the surviving gap and keeps its `intent_id` (attack R3-INTEGRITY-04). The
/// intent asks before every page. The engine asks for the fill order in every scheduling snapshot, so the
/// fills that start, not only those already waiting for a page slot, go by `GapPriority` (PN-S48).
///
/// ```swift
/// switch try source.assignment(for: payload.intent, in: snapshot) {
/// case .assigned(let gap, let priority, let batch): page(gap, priority, batch)
/// case .ended: succeed()
/// }
/// ```
package protocol GapFillWorkSource: Sendable {
    /// The work row whose `intent_id` is `intent`, read in a snapshot.
    func assignment(for intent: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> GapFillAssignment
    /// The `intent_id` of every work row, most urgent `GapPriority` first and, within one priority, the work of
    /// the older gap (smaller origin commit) first, read in a snapshot.
    func fillOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [IntentID]
}

/// What a notification gap fill should do next.
package enum GapFillAssignment: Sendable, Equatable {
    /// Fill this gap of the intent's room, scheduled at this priority.
    case assigned(gap: GapID, priority: GapPriority, batch: GapFillBatch = .recent)
    /// No work row carries the intent's ID: the intent succeeds without a request.
    case ended
}

/// Recent notifications arrive in small pages. Once those are covered, ask for three pages per
/// round trip. The ledger still accounts in the original 100-event units, including across upgrades.
package enum GapFillBatch: Int64, Sendable {
    case recent = 100
    case deep = 300

    /// Short replies from a server with a lower limit cost only the work they actually filled.
    package static func units(placing count: Int) -> Int64 {
        max(1, (Int64(count) + recent.rawValue - 1) / recent.rawValue)
    }
}

/// Scheduling order of notification gap fills (FabricSync; PN persists it in `notify_gap_work.priority`).
package enum GapPriority: Int64, PersistedCode, Comparable, CaseIterable, Sendable {
    /// A gap in a two-member room.
    case twoMemberRoom = 1
    /// A gap whose batch held a highlight.
    case highlightInBatch = 2
    /// Any other gap.
    case other = 3
    /// A fill that already placed 2 pages; runs after every other gap's first pages.
    case deep = 4

    /// More urgent first.
    package static func < (lhs: GapPriority, rhs: GapPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Creates `sync.notificationGapFill` intents (DC 7.4 `createNotificationGapFill(room:gap:priority:)`), called by
/// PN's ledger in the transaction that placed the gap (PN 1.7.7 step 1).
///
/// The payload holds the room (and the intent's own ID, which the intent addresses its work by); the
/// idempotency key, the room and the gap ID at creation, only deduplicates creation. The priority lives in
/// PN's work row, which the intent reads before each page.
///
/// ```swift
/// let intent = try NotificationGapFills(kinds: kinds).create(room: room, gap: gap, priority: .other, trace: trace, in: &txn)
/// ```
package struct NotificationGapFills: Sendable {
    /// Creates the intents.
    private let creator: IntentCreator

    /// A creator over `kinds`, where `NotificationGapFillKind` is registered.
    package init(kinds: IntentKindRegistry) {
        creator = IntentCreator(kinds: kinds)
    }

    /// Creates the fill of `gap` in `room` and returns its intent ID (the live one when the same gap's fill
    /// exists already).
    package func create(room: RoomId, gap: GapID, priority: GapPriority, trace: TraceID, in txn: inout WriteTransaction) throws(StoreFailure)
        -> IntentID
    {
        let id = IntentID.random()
        let new = NewIntent<NotificationGapFillKind>(
            id: id, payload: NotificationGapFillPayload(intent: id, room: room),
            key: IdempotencyKey(kind: NotificationGapFillKind.id, naturalText: "gapfill:\(room.rawValue)|\(gap.value)"), source: .internalWork,
            dependencies: [], trace: trace)
        switch try creator.insert(new, in: &txn) {
        case .inserted(let intent), .alreadyPresent(let intent), .alreadyLive(let intent): return intent
        }
    }
}

/// At most two notification gap fills request pages at once per account, the most urgent `GapPriority` first
/// (DC 7.4, PN 1.7.7); within one priority, first come first served. It orders only the fills the engine has
/// started (at most its four independent slots); which fills start is the engine's start order, which
/// `NotificationGapFillKind.startOrder(in:)` ranks by the same priority.
///
/// ```swift
/// await throttle.acquire(priority)
/// let page = try await exchange.fetch(plan, size: .gapFill, priority: .prefetch, trace: trace)
/// await throttle.release()
/// ```
package actor GapFillThrottle {
    /// The most pages in flight.
    private let limit: Int
    /// Pages in flight.
    private var running = 0
    /// Waiting fills, kept in priority order.
    private var waiting: [ThrottleWaiter] = []
    /// The arrival counter that keeps one priority first come first served.
    private var arrivals: UInt64 = 0

    /// A throttle of DC 7.4's two pages in flight.
    package init() {
        limit = 2
    }

    /// Waits for a slot; the most urgent waiter is served first.
    package func acquire(_ priority: GapPriority) async {
        guard running >= limit || !waiting.isEmpty else {
            running += 1
            return
        }
        arrivals &+= 1
        let arrival = arrivals
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            waiting.append(ThrottleWaiter(priority: priority, arrival: arrival, resumer: resumer))
            waiting.sort { $0.priority == $1.priority ? $0.arrival < $1.arrival : $0.priority < $1.priority }
        }
    }

    /// Frees a slot and hands it to the most urgent waiter.
    package func release() {
        guard !waiting.isEmpty else {
            running = max(running - 1, 0)
            return
        }
        waiting.removeFirst().resumer.resume(returning: ())
    }

    /// Pages in flight now.
    package var inFlight: Int {
        running
    }
}

/// One fill waiting for a slot.
private struct ThrottleWaiter {
    /// Its priority.
    let priority: GapPriority
    /// When it arrived.
    let arrival: UInt64
    /// Resumes it holding the slot (a tracked wait, backbone 3.7).
    let resumer: TrackedResumer<Void, Never>
}
