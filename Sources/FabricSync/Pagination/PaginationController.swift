package import FabricAPI
package import FabricCore
package import FabricStore

/// Per-room, per-direction pagination with one request in flight per room and direction (DC 7.4); one per
/// account, in the owner.
///
/// | Rule | How |
/// |------|-----|
/// | One request per room and direction | A demand for a room and direction already loading waits for that load's result. |
/// | `to`-bounded | Every page is bounded by the gap's other side when it has one (`GapTarget.plan`). |
/// | Progress required | A page whose `end` repeats a token this demand already used, with an empty chunk, counts against the gap; the third makes it `unavailable` (`PageExchange`). |
/// | Empty chunks continue under budget | A demand sends at most 10 requests, empty pages included, then waits for the next scroll. |
/// | Errors never mean "start of room" | A failed request makes the gap `failing` with a retry instant from the retry policy; only the merge places boundaries. |
/// | Visible items, not events | `visibleGap` pages until enough rows that render were added (`PageVisibility`). |
/// | Stale results discarded | Every commit checks the room's `room_epoch` and the gap's tokens (Law 19). |
///
/// Views express demand through the repository; layout never requests. A focused view goes to the
/// `ContextLoader`; a thread view's gap and the thread list go to the `ThreadLoader` (DC 8.5), one request per
/// thread gap and per thread list page in flight, a failed thread gap waiting for its retry instant like a room gap.
///
/// ```swift
/// let result = await controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(30)))
/// ```
package actor PaginationController {
    /// Page requests and commits.
    private let exchange: PageExchange
    /// The store's readers.
    private let readers: ReaderPool
    /// Focused views.
    private let focusLoader: ContextLoader
    /// Thread gaps and the thread list.
    private let threads: ThreadLoader
    /// Loads in flight per room and direction.
    private var flights = SingleFlight<PaginationKey, PaginationResult>()
    /// The state of each room and direction that paginated.
    private var states: [PaginationKey: PaginationState] = [:]
    /// Gaps waiting for their retry instant, in this process.
    private var retries: [GapID: GapRetry] = [:]
    /// Fills in flight per thread gap.
    private var threadFlights = SingleFlight<ThreadGapID, PaginationResult>()
    /// Thread list pages in flight.
    private var listFlights = SingleFlight<ThreadListKey, PaginationResult>()
    /// Thread gaps waiting for their retry instant, in this process.
    private var threadRetries: [ThreadGapID: GapRetry] = [:]
    /// Each thread gap's failed or non-progressing requests since its last placed page, in this process: the
    /// retry policy's attempt, so its waits grow.
    private var threadAttempts: [ThreadGapID: Int64] = [:]

    /// The most requests one demand sends (DC 7.4 "up to 10 requests per demand").
    private static let requestBudget = 10

    /// A controller over `exchange`, whose clock also times its retry instants.
    package init(exchange: PageExchange, readers: ReaderPool, focus: ContextLoader, threads: ThreadLoader) {
        self.exchange = exchange
        self.readers = readers
        focusLoader = focus
        self.threads = threads
    }

    /// Runs `demand`; returns when its commits (or a typed failure) happened.
    package func paginate(_ demand: PaginationDemand) async -> PaginationResult {
        switch demand {
        case .focus(let room, let event):
            return .focused(await focusLoader.focus(on: event, in: room, trace: .random()))
        case .threadGap(let gap, let target):
            return await fillThread(gap, target: target)
        case .threadList(let room, let from):
            return await listThreads(of: room, from: from)
        case .visibleGap, .notificationGapFill, .unreadGap, .searchBackfill:
            break
        }
        let target: GapTarget?
        do {
            target = try await readers.read { snapshot throws(StoreFailure) in try Self.target(of: demand, in: snapshot) }.value
        } catch {
            return .storeFailed(error)
        }
        guard let target else {
            return .nothingToFill
        }
        if case .unavailable = target.record.fill {
            return .unavailable(target.gap)
        }
        if let retry = retries[target.gap], exchange.now < retry.at {
            return .failing(target.gap, retry.failure)
        }
        let key = PaginationKey(room: target.room, direction: target.plan.direction)
        guard case .leading = flights.lead(key) else {
            return await withCheckedContinuation { flights.wait(for: key, $0) }
        }
        states[key] = .loading(target.gap)
        let result = await run(demand, from: target, key: key)
        flights.finish(key, with: result)
        return result
    }

    /// The state of `room`'s pagination in `direction`.
    package func state(of room: RoomId, _ direction: PaginationDirection) -> PaginationState {
        states[PaginationKey(room: room, direction: direction)] ?? .idle
    }

    /// How many demands of `room` in `direction` wait for the load in flight (diagnostics and tests).
    package func waitingDemands(of room: RoomId, _ direction: PaginationDirection) -> Int {
        flights.waiters(of: PaginationKey(room: room, direction: direction))
    }

    /// How many demands of `gap` wait for the thread fill in flight (diagnostics and tests).
    package func waitingThreadDemands(of gap: ThreadGapID) -> Int {
        threadFlights.waiters(of: gap)
    }

    /// The user's retry of a gap shown as "history unavailable here": the gap is `idle` with no attempts again
    /// (DC 7.4), and its retry instant is forgotten.
    package func resetUnavailable(_ gap: GapID) async throws(StoreFailure) {
        retries[gap] = nil
        guard let target = try await readers.read({ snapshot throws(StoreFailure) in try GapTargets.read(gap, in: snapshot) }).value else {
            return
        }
        try await exchange.reset(gap, in: target.room)
    }

    /// Fills `gap` of a thread view, one request in flight per gap: further demands for it wait for its result.
    private func fillThread(_ gap: ThreadGapID, target: VisibleItemTarget) async -> PaginationResult {
        if let retry = threadRetries[gap], exchange.now < retry.at {
            return .threadFailing(gap, retry.failure)
        }
        guard case .leading = threadFlights.lead(gap) else {
            return await withCheckedContinuation { threadFlights.wait(for: gap, $0) }
        }
        let result = await runThread(gap, target: target)
        threadFlights.finish(gap, with: result)
        return result
    }

    /// Pages into a thread gap until it closes, `target` replies were placed, a page makes no progress, or the
    /// budget of requests is spent (empty pages with a new `next_batch` included).
    private func runThread(_ gap: ThreadGapID, target: VisibleItemTarget) async -> PaginationResult {
        let trace = TraceID.random()
        var tally = PageTally()
        while true {
            let fill: ThreadFill
            do {
                fill = try await threads.fill(gap, trace: trace)
            } catch {
                switch error {
                case .store(let failure):
                    return .storeFailed(failure)
                case .network(let failure):
                    return threadFailed(failure, gap: gap, tally: tally)
                }
            }
            switch fill {
            case .gapGone:
                return tally.requests == 0 ? .nothingToFill : .paged(tally.report(.gapClosed))
            case .discardedStale:
                tally.requests += 1
                return .paged(tally.report(.discardedStale))
            case .noProgress:
                tally.requests += 1
                let attempts = (threadAttempts[gap] ?? 0) + 1
                threadAttempts[gap] = attempts
                threadRetries[gap] = GapRetry(at: exchange.now + Self.backoff(attempts: attempts), failure: .serverTransient)
                return .paged(tally.report(.noProgress))
            case .placed(let replies, let after):
                tally.requests += 1
                tally.placed += replies
                tally.visible += replies
                threadRetries[gap] = nil
                threadAttempts[gap] = nil
                if case .closed = after {
                    return .paged(tally.report(.gapClosed))
                }
                if tally.visible >= target.count {
                    return .paged(tally.report(.targetReached))
                }
                if tally.requests >= Self.requestBudget {
                    return .paged(tally.report(.budgetSpent))
                }
            }
        }
    }

    /// A failed `/relations` request: the gap may be asked again after the retry policy's delay.
    private func threadFailed(_ failure: NetworkFailure, gap: ThreadGapID, tally: PageTally) -> PaginationResult {
        guard let failureClass = failure.failureClass else {
            return .paged(tally.report(.discardedStale))
        }
        let attempts = (threadAttempts[gap] ?? 0) + 1
        threadAttempts[gap] = attempts
        let decision = RetryPolicy.decide(failureClass, profile: .userVisible, attempt: Self.attempt(attempts), idempotency: .idempotent, jitter: .none)
        if case .retry(let delay) = decision {
            threadRetries[gap] = GapRetry(at: exchange.now + delay, failure: failureClass)
        }
        return .threadFailing(gap, failureClass)
    }

    /// One page of `room`'s thread list, one request in flight per room and page.
    private func listThreads(of room: RoomId, from: PaginationToken?) async -> PaginationResult {
        let key = ThreadListKey(room: room, from: from)
        guard case .leading = listFlights.lead(key) else {
            return await withCheckedContinuation { listFlights.wait(for: key, $0) }
        }
        let result: PaginationResult
        do {
            result = .threadListed(try await threads.threadList(of: room, from: from, trace: .random()))
        } catch {
            switch error {
            case .store(let failure):
                result = .storeFailed(failure)
            case .network(let failure):
                result = failure.failureClass.map { .threadListFailing(room, $0) } ?? .paged(PageTally().report(.discardedStale))
            }
        }
        listFlights.finish(key, with: result)
        return result
    }

    /// Pages from `first` until the demand stops.
    private func run(_ demand: PaginationDemand, from first: GapTarget, key: PaginationKey) async -> PaginationResult {
        let trace = TraceID.random()
        let profile = DemandProfile(demand, room: first.room)
        var tally = PageTally()
        var current = first
        while true {
            let plan = current.plan
            guard let from = plan.from else {
                return settle(key, .paged(tally.report(.gapClosed)))
            }
            let page: ReceivedPage
            do {
                page = try await exchange.fetch(plan, size: profile.size, priority: profile.priority, trace: trace)
            } catch {
                return await failed(error, target: current, profile: profile, key: key, tally: tally, trace: trace)
            }
            tally.requests += 1
            let commit: PageCommit
            do {
                commit = try await exchange.commit(page, used: tally.used + [from], purpose: profile.purpose, trace: trace)
            } catch {
                return settle(key, .storeFailed(error))
            }
            tally.used.append(from)
            retries[current.gap] = nil
            let next: GapID
            switch commit {
            case .discardedStale:
                return settle(key, .paged(tally.report(.discardedStale)))
            case .noProgress(.unavailable), .mergeFaulted:
                return settle(key, .paged(tally.report(.unavailable(current.gap))))
            case .noProgress:
                retries[current.gap] = GapRetry(at: exchange.now + Self.backoff(attempts: current.record.attempts + 1), failure: .serverTransient)
                return settle(key, .paged(tally.report(.noProgress)))
            case .merged(let effect):
                tally.add(effect)
                switch effect.gap {
                case .closed:
                    return settle(key, .paged(tally.report(.gapClosed)))
                case .boundary(let boundary):
                    states[key] = .exhausted(boundary)
                    return .paged(tally.report(.boundary(boundary)))
                case .mergedInto(let survivor):
                    next = survivor
                case .open:
                    next = current.gap
                }
            }
            if let stop = profile.stop(after: tally, budget: Self.requestBudget) {
                return settle(key, .paged(tally.report(stop)))
            }
            do {
                guard let reread = try await readers.read({ snapshot throws(StoreFailure) in try GapTargets.read(next, in: snapshot) }).value else {
                    return settle(key, .paged(tally.report(.gapClosed)))
                }
                current = reread
            } catch {
                return settle(key, .storeFailed(error))
            }
        }
    }

    /// Records a failed request on the gap and decides when it may be retried.
    private func failed(
        _ failure: NetworkFailure, target: GapTarget, profile: DemandProfile, key: PaginationKey, tally: PageTally, trace: TraceID
    ) async -> PaginationResult {
        guard let failureClass = failure.failureClass else {
            return settle(key, .paged(tally.report(.discardedStale)))
        }
        let fill: GapFillState
        do {
            fill = try await exchange.commitFailure(failure, plan: target.plan, purpose: profile.purpose, trace: trace)
        } catch {
            return settle(key, .storeFailed(error))
        }
        if case .unavailable = fill {
            return settle(key, .unavailable(target.gap))
        }
        let decision = RetryPolicy.decide(
            failureClass, profile: .userVisible, attempt: Self.attempt(target.record.attempts + 1), idempotency: .idempotent, jitter: .none)
        if case .retry(let delay) = decision {
            retries[target.gap] = GapRetry(at: exchange.now + delay, failure: failureClass)
        }
        states[key] = .failing(target.gap, failureClass)
        return .failing(target.gap, failureClass)
    }

    /// Returns `result` with the room and direction idle again.
    private func settle(_ key: PaginationKey, _ result: PaginationResult) -> PaginationResult {
        states[key] = .idle
        return result
    }

    /// The gap a demand pages into, read in one snapshot.
    private static func target(of demand: PaginationDemand, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> GapTarget? {
        switch demand {
        case .visibleGap(let gap, _), .notificationGapFill(let gap): try GapTargets.read(gap, in: snapshot)
        case .unreadGap(let room): try GapTargets.newestInMain(of: room, in: snapshot)
        case .searchBackfill(let room): try GapTargets.oldestInMain(of: room, in: snapshot)
        case .focus, .threadGap, .threadList: nil
        }
    }

    /// The backoff after the gap's `attempts`-th counted failure, under the `userVisible` profile.
    private static func backoff(attempts: Int64) -> Duration {
        RetryPolicy.backoff(profile: .userVisible, attempt: attempt(attempts), jitter: .none)
    }

    /// A counted attempt from a gap's attempt column.
    private static func attempt(_ attempts: Int64) -> RetryAttempt {
        (try? RetryAttempt(Int(min(max(attempts, 1), Int64(Int32.max))))) ?? .first
    }
}

/// One page of a room's thread list: the unit of its single flight.
struct ThreadListKey: Hashable, Sendable {
    /// The room.
    let room: RoomId
    /// The page's `from`, absent for the newest roots.
    let from: PaginationToken?
}

/// A room and a direction: the unit of single flight.
struct PaginationKey: Hashable, Sendable {
    /// The room.
    let room: RoomId
    /// The direction.
    let direction: PaginationDirection
}

/// When a failing gap may be requested again.
private struct GapRetry: Sendable {
    /// The retry instant.
    let at: ContinuousClock.Instant
    /// The failure reported until then.
    let failure: FailureClass
}

/// What one demand's pages have done so far.
private struct PageTally {
    /// Requests sent.
    var requests = 0
    /// Events placed.
    var placed = 0
    /// Rows that render.
    var visible = 0
    /// The `from` tokens this demand used, for the progress rule.
    var used: [PaginationToken] = []
    /// The merges' reports.
    var reports: [MergeReport] = []

    /// Adds a merged page.
    mutating func add(_ effect: PageEffect) {
        placed += effect.placed
        visible += effect.visible
        reports.append(effect.report)
    }

    /// The report of a demand that stopped for `stop`.
    func report(_ stop: PaginationStop) -> PaginationReport {
        PaginationReport(requests: requests, placed: placed, visible: visible, reports: reports, stop: stop)
    }
}

/// What a demand asks of each page and when it stops.
private struct DemandProfile {
    /// The commits' purpose.
    let purpose: PaginationPurpose
    /// The page size.
    let size: PageSize
    /// The requests' priority.
    let priority: RequestPriority
    /// The rows a `visibleGap` demand wants, or the demand's other stopping rule.
    let goal: DemandGoal

    /// The profile of `demand` in `room`.
    init(_ demand: PaginationDemand, room: RoomId) {
        switch demand {
        case .visibleGap(_, let target):
            self.init(purpose: .visibleGap(room), size: .visible, priority: .visible, goal: .visibleRows(target.count))
        case .notificationGapFill:
            self.init(purpose: .notificationGapFill, size: .gapFill, priority: .prefetch, goal: .onePage)
        case .unreadGap:
            self.init(purpose: .unreadPrefetch, size: .gapFill, priority: .prefetch, goal: .untilGapEnds)
        case .searchBackfill, .focus, .threadGap, .threadList:
            self.init(purpose: .searchBackfill, size: .gapFill, priority: .maintenance, goal: .untilGapEnds)
        }
    }

    /// A profile from its parts.
    private init(purpose: PaginationPurpose, size: PageSize, priority: RequestPriority, goal: DemandGoal) {
        self.purpose = purpose
        self.size = size
        self.priority = priority
        self.goal = goal
    }

    /// Why the demand stops after a merged page that left the gap open, if it does.
    func stop(after tally: PageTally, budget: Int) -> PaginationStop? {
        switch goal {
        case .visibleRows(let target) where tally.visible >= target: .targetReached
        case .onePage: .pageDone
        case .visibleRows, .untilGapEnds: tally.requests >= budget ? .budgetSpent : nil
        }
    }
}

/// What a demand pages for.
private enum DemandGoal {
    /// This many rows that render.
    case visibleRows(Int)
    /// One page.
    case onePage
    /// Until the gap closes or the budget ends.
    case untilGapEnds
}
