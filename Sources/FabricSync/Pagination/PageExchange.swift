package import FabricAPI
package import FabricCore
internal import FabricProtocol
package import FabricStore

/// One `/messages` page into one gap: the request built from the gap's tokens and its commit (DC 7.4), shared
/// by the pagination controller's demands and `sync.notificationGapFill`.
///
/// The request is `to`-bounded by the gap's other side when it has one (D5, D19), asks for lazily loaded
/// members (their events go to `member_profile_seen`, D7) and excludes nothing, since a filter would change
/// continuity. The commit applies the page only when the room's `room_epoch` and the gap's tokens are what the
/// request was built from (backbone 6.3, Law 19); it merges inside the room's savepoint with every follow-up
/// write of the placed events (receipts, bundles, members, redactions), applies the progress rule, and keeps the
/// gap's fill state:
///
/// | Page | Gap after the commit |
/// |------|----------------------|
/// | merged, gap still open | `idle`, attempts reset; its token moved to `end` |
/// | empty, `end` equal to `from` or to a token this demand already used | `retrying(noProgress)`; the third makes it `unavailable` |
/// | the merge throws an isolatable failure (a deterministic fault) | `unavailable`, and the room's anomaly `quarantined` unless it is already degraded |
/// | refused for good | `unavailable` ("history unavailable here", the user's retry resets it) |
/// | failed transiently | `retrying(<class>)`, attempts counted, retried under the retry policy |
///
/// Errors never mean "start of room": only the merge rules of DC 7.3 place `roomStart` or `visibilityLimit`.
///
/// ```swift
/// let page = try await exchange.fetch(target.plan, size: .visible, priority: .visible, trace: trace)
/// let commit = try await exchange.commit(page, used: used, purpose: .visibleGap(room), trace: trace)
/// ```
package struct PageExchange: Sendable {
    /// The coordinator.
    private let sender: any RequestSender
    /// The account the requests are sent for.
    private let scope: RequestScope
    /// The writer of page commits.
    private let writer: FencedWriter
    /// The follow-up writes of placed events.
    private let settlement: FetchedEventSettlement
    /// Records a deterministic merge fault.
    private let anomalies: RoomAnomalies
    /// The process's clocks: every commit's `now` is their continuous reading (backbone 3.7).
    private let time: TimeSource

    /// An exchange for `account`'s store, committing on `time`'s continuous clock.
    package init(
        sender: any RequestSender, account: AccountKey, writer: FencedWriter, settlement: FetchedEventSettlement, anomalies: RoomAnomalies,
        time: TimeSource
    ) {
        self.sender = sender
        scope = .account(account)
        self.writer = writer
        self.settlement = settlement
        self.anomalies = anomalies
        self.time = time
    }

    /// The current instant on the process's continuous clock: retry instants and every commit's `now`.
    var now: ContinuousClock.Instant {
        time.continuousNow
    }

    /// Sends the page request of `plan`.
    func fetch(_ plan: PagePlan, size: PageSize, priority: RequestPriority, trace: TraceID) async throws(NetworkFailure) -> ReceivedPage {
        let request = GetRoomEvents(
            roomId: plan.target.room, dir: plan.direction == .backward ? .b : .f, from: plan.from, to: plan.to, limit: size.value,
            filter: Self.lazyMembers)
        let received = try await sender.read(request, scope: scope, options: ReadOptions(base: SendOptions(priority: priority, trace: trace)))
        return ReceivedPage(plan: plan, response: received.value, receivedAt: received.receivedAt)
    }

    /// Commits a received page in its own transaction with origin `.pagination(trace, purpose)`; a page of the background
    /// history sync (`searchBackfill`) first lets an announced live commit go (`WriteUrgency`).
    func commit(_ page: ReceivedPage, used: [PaginationToken], purpose: PaginationPurpose, trace: TraceID) async throws(StoreFailure)
        -> PageCommit
    {
        if case .searchBackfill = purpose {
            await writer.urgency.yield()
        }
        let context = CommitContext(attention: .none, now: now, receivedAt: page.receivedAt)
        return try await writer.write(.pagination(trace, purpose), context: context) { txn throws(StoreFailure) in
            try record(page, used: used, trace: trace, in: &txn)
        }.value
    }

    /// Commits a failed page request: a definitive rejection makes the gap `unavailable`, any other failure
    /// counts an attempt with the failure's class.
    func commitFailure(_ failure: NetworkFailure, plan: PagePlan, purpose: PaginationPurpose, trace: TraceID) async throws(StoreFailure)
        -> GapFillState
    {
        let now = self.now
        return try await writer.write(.pagination(trace, purpose), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in
            try recordFailure(failure, plan: plan, in: &txn)
        }.value
    }

    /// The user's retry of an `unavailable` gap: `idle` with no attempts again (DC 7.4).
    func reset(_ gap: GapID, in room: RoomId) async throws(StoreFailure) {
        let now = self.now
        _ = try await writer.write(.pagination(.random(), .visibleGap(room)), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in
            guard try GapTargets.read(gap, in: txn)?.record.fill == .unavailable else {
                return
            }
            try GapTargets.reset(gap, room: room, in: &txn)
        }
    }

    /// The commit body of a received page (DC 7.4), for callers that already hold a transaction.
    func record(_ page: ReceivedPage, used: [PaginationToken], trace: TraceID, in txn: inout WriteTransaction) throws(StoreFailure)
        -> PageCommit
    {
        let target = page.plan.target
        guard let current = try GapTargets.read(target.gap, in: txn), current.roomEpoch == target.roomEpoch,
            current.record.tokens == target.record.tokens
        else {
            return .discardedStale
        }
        let wireOrder: WireOrder = page.plan.direction == .backward ? .newestFirst : .oldestFirst
        let sorted = ReceivedRoomEvents(page.response.chunk, room: target.room, wireOrder: wireOrder, arrival: .pagination)
        let end = try page.response.end.map(Self.token)
        if sorted.events.isEmpty, let end, end == page.plan.from || used.contains(end) {
            return .noProgress(
                try GapTargets.recordFailure(target.gap, room: target.room, failure: .noProgress, limit: .progressRule, in: &txn))
        }
        let batch = try sorted.batch(edges: .page)
        let outcome: MergeOutcome
        do {
            outcome = try txn.isolated(.room(target.room)) { txn throws(StoreFailure) in
                let outcome = try TimelineMerge.apply(
                    batch, at: .gap(target.gap, page.plan.direction), evidence: .paginationResponse(end: end, bound: page.plan.bound), in: &txn)
                try settlement.afterMerge(outcome, of: sorted, members: page.response.state ?? [], in: &txn)
                return outcome
            }
        } catch {
            guard case .isolatable = error.scope else {
                throw error
            }
            try GapTargets.markUnavailable(target.gap, room: target.room, in: &txn)
            try anomalies.reportUnlessDegraded(.quarantined, room: target.room, trace: trace, in: &txn)
            return .mergeFaulted
        }
        guard case .applied(let report) = outcome else {
            return .discardedStale
        }
        try GapTargets.markProgress(target.gap, room: target.room, in: &txn)
        return .merged(try PageEffect(report: report, gap: target.gap, sorted: sorted, end: end, in: txn))
    }

    /// The failure body: `unavailable` for a definitive rejection, `retrying` with the class otherwise.
    func recordFailure(_ failure: NetworkFailure, plan: PagePlan, in txn: inout WriteTransaction) throws(StoreFailure) -> GapFillState {
        let target = plan.target
        switch failure.failureClass {
        case .permanent:
            try GapTargets.markUnavailable(target.gap, room: target.room, in: &txn)
            return .unavailable
        case .some(let failureClass):
            return try GapTargets.recordFailure(target.gap, room: target.room, failure: GapFailureName(failureClass), limit: .never, in: &txn)
        case .none:
            return .idle
        }
    }

    /// The filter of every page: lazily loaded members, nothing excluded.
    private static let lazyMembers = "{\"lazy_load_members\":true}"

    /// A token from a response; a server token Fabric cannot carry is a protocol violation of that page.
    private static func token(_ text: String) throws(StoreFailure) -> PaginationToken {
        do {
            return try PaginationToken(text)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a page carried an unusable end token"))
        }
    }
}

/// The number of events a page asks for.
struct PageSize: Sendable, Hashable {
    /// The `limit`.
    let value: Int64

    /// A page of an open timeline (DC 7.4): 200 events, under both servers' cap of 1,000, so one page holds about ten
    /// screens of messages and the next scroll reads stored rows instead of asking again (the owner's report of
    /// 2026-11-22: pages of 50 were used up within the next scroll). Unlike the history fetch's 250 and the gap fill's
    /// 100, so a request's purpose stays readable from its `limit`.
    static let visible = PageSize(value: 200)
    /// A page of the notification gap fill (DC 7.4 "100 events").
    static let gapFill = PageSize(value: GapFillBatch.recent.rawValue)
    /// A page of the history fetch for search (`docs/research/search-coverage.md` 2.2: 250 events, under both servers'
    /// cap of 1,000).
    static let history = PageSize(value: 250)
}

/// A page as the server answered it, with the plan it answered.
struct ReceivedPage: Sendable {
    /// What was asked.
    let plan: PagePlan
    /// The answer.
    let response: GetRoomEventsResponse
    /// When it finished arriving.
    let receivedAt: ContinuousClock.Instant
}

/// What one page commit did.
enum PageCommit: Sendable, Equatable {
    /// The page was merged.
    case merged(PageEffect)
    /// An empty page that moved nothing: the gap's state after counting it.
    case noProgress(GapFillState)
    /// The merge threw an isolatable failure: the gap is `unavailable`.
    case mergeFaulted
    /// The room's epoch or the gap's tokens changed since the request was built: nothing was written.
    case discardedStale
}

/// What a merged page did.
struct PageEffect: Sendable, Equatable {
    /// The merge's report.
    let report: MergeReport
    /// Events newly placed in any sequence.
    let placed: Int
    /// Of those, the ones that render as rows of their own.
    let visible: Int
    /// The site gap after the page.
    let gap: GapAfterPage

    /// The effect of `report` on `gap`, counting the page's placed events.
    init(report: MergeReport, gap: GapID, sorted: ReceivedRoomEvents, end: PaginationToken?, in txn: borrowing WriteTransaction)
        throws(StoreFailure)
    {
        self.report = report
        let placedNids = Set(report.placedInMain.map(\.event) + report.placedInIslands)
        var visible = 0
        for envelope in sorted.envelopes {
            guard case .interned(let reference) = try txn.lookup(envelope.eventId), placedNids.contains(reference.nid) else {
                continue
            }
            visible += PageVisibility.rendersAsRow(envelope) ? 1 : 0
        }
        placed = placedNids.count
        self.visible = visible
        if try txn.query(TimelineReadSQL.gapByID, gap).first != nil {
            self.gap = .open
        } else if let survivor = report.gapsCoalesced.first(where: { $0.deleted == gap })?.survivor {
            self.gap = .mergedInto(survivor)
        } else if let boundary = report.boundariesPlaced.last {
            self.gap = .boundary(boundary)
        } else {
            self.gap = .closed
        }
    }
}

/// Where a page left its gap.
enum GapAfterPage: Sendable, Equatable {
    /// Still open, with its token moved on.
    case open
    /// Closed: the page reached the other side.
    case closed
    /// Replaced by a boundary: the start of the room, or of the history the user may see.
    case boundary(TimelineBoundary)
    /// Coalesced into an older gap, which keeps its ID.
    case mergedInto(GapID)
}
