package import FabricCore
package import FabricStore
package import FabricSync
internal import os
internal import Synchronization

/// The history sync (owner 2026-11-22; `docs/research/search-coverage.md` 2.2): pages every joined conversation's main
/// timeline back to its start or to the oldest message the person may read. It then reconciles thread order from the
/// stored timeline and fetches missing replies. Both phases use the lease's `PaginationController`, so background and
/// visible history share in-flight requests. Fetched messages use the same decryption and indexing path as a scroll's
/// page (DC 7.4).
///
/// | Rule | How |
/// |------|-----|
/// | Several at once, the window first | Up to `inFlightLimit` (3) pages in flight, each of another conversation, at request priority `maintenance`. The pagination class has 4 slots per account, priority-ordered, so one is always free and what the person is looking at (a scroll, an open conversation's page, at `visible`) never waits for a slot behind the sync; the sync does not wait for the app's other requests (pictures, profiles, sends), which use other classes. At most ten page starts a second, five on battery. |
/// | The server's limits | A 429 holds that operation for the server's whole `retry_after` (`RateLimitGate`) and fails the page, which backs that conversation off. |
/// | Order | `HistoryFetchOrder`: asked-for rooms, then the recent messages of every conversation, then older pages newest first across conversations; re-planned after each page. |
/// | Resumes | It keeps nothing of its own on disk: where each room stands is its stored gaps, and a page commits whole with its gap's tokens (DC 7.4), so after a quit or a crash the next page is the one after the last committed. |
/// | Threads | Once no eligible main history remains, visit the known unfinished threads a page per root per round. Main history is checked again between pages. Existing thread gaps and room continuity counters cover upgrades and restarts. |
/// | Ends | Completed main and thread spans are skipped. A main gap the controller made `unavailable` is never asked again. |
/// | Fails at a bounded pace | A room whose page fails waits 30 s, doubling to an hour; after six failures in a row it waits for the next launch or a Retry. |
/// | Limited connection | On Low Data Mode or an expensive path (a phone's hotspot) it still brings every conversation its recent page, one page at a time, and pauses before older history (a room the person asked for still goes). |
/// | Calls | While a call is active in the account (`HistorySyncBoard.setCallActive`) it starts no page. |
/// | Power and disk | Low Power Mode or a low battery pause it; on battery it runs at half pace (`HistoryFetchPace`); below `diskFloor` of free space on the account's volume it pauses. |
/// | Progress | Its live state is on the `HistorySyncBoard`, which the Settings page reads. |
/// | People | Once every conversation has its recent messages, it asks for the whole member list of each conversation whose list is partial (`sync.loadMembers`, most recently active first), at most `memberLoadLimit` live at once, so names and pictures of everyone are on the device. |
///
/// `drain()` pages until nothing can be paged now and says why; `HistoryFetchLoop` calls it on every commit and recovery.
///
/// ```swift
/// let fetch = HistoryFetch(parts: parts)
/// switch await fetch.drain() { case .finished: break; case .retry(let after): ...; case .paused, .cancelled: break }
/// ```
package final class HistoryFetch: Sendable {
    /// The most failures in a row before a room waits for the next launch.
    package static let failureLimit = 6
    /// The first wait after a failed page; it doubles up to `longestRetry`.
    package static let firstRetry = Duration.seconds(30)
    /// The longest wait after a failed page.
    package static let longestRetry = Duration.seconds(3_600)
    /// The most pages in flight at once: one fewer than the pagination class's 4 slots, so the window never waits for a
    /// slot behind the sync.
    package static let inFlightLimit = 3
    /// The pages in flight on a limited connection.
    package static let limitedInFlightLimit = 1

    /// The pages in flight on a network of `cost`.
    static func pagesInFlight(on cost: NetworkCost) -> Int {
        switch cost {
        case .normal: inFlightLimit
        case .limited: limitedInFlightLimit
        }
    }
    /// The free space on the account's volume below which the sync pauses: 5 GB (`docs/research/search-coverage.md` 2.5).
    package static let diskFloor: Int64 = 5_000_000_000
    /// The most member-list loadings the sync keeps live at once (each is one `GET /members`, which can be large).
    package static let memberLoadLimit = 2
    /// How long a room asked for its members is not asked again while its list is still partial.
    package static let memberAskInterval = Duration.seconds(120)

    /// What the fetch works with.
    private let parts: HistoryFetchParts
    /// The awake clock of its pace and retries.
    private let clock: OpenedClock

    /// A fetch over `parts`.
    package init(parts: HistoryFetchParts) {
        self.parts = parts
        clock = OpenedClock.continuous(of: parts.time)
    }

    /// Moves `room` to the front of the fetch until it is complete (a gap on screen, a search's scope). It never adds a
    /// request beyond the fetch's own.
    package func ask(_ room: RoomId) {
        parts.board.ask(room)
    }

    /// Wakes from the board: a Retry or an ask.
    package func wakeups() -> TrackedStream<Void> {
        parts.board.wakeups()
    }

    /// Pages until no room can be paged now; returns why it stopped.
    package func drain() async -> HistoryFetchStop {
        let stop = await withTrackedTaskGroup(in: parts.time.activity, of: HistoryPageOutcome.self) { group -> HistoryFetchStop in
            var running = 0
            var leaseEnded = false
            var threadPlan: ThreadHistoryPass?
            while true {
                if Task.isCancelled {
                    group.cancelAll()
                    return .cancelled
                }
                if running < Self.pagesInFlight(on: parts.network.cost()), !leaseEnded {
                    switch await nextStart() {
                    case .start(let room, let interval):
                        guard await waitForTurn(interval: interval) else {
                            group.cancelAll()
                            return .cancelled
                        }
                        let paging = parts.paging
                        group.addTask("historyFetch.page") { HistoryPageOutcome(room: room, result: await paging(.historyFetch(room))) }
                        running += 1
                        continue
                    case .stop(let stop) where running == 0:
                        if threadPlan == nil { await askForMembers() }
                        if case .finished = stop, !leaseEnded {
                            if threadPlan == nil {
                                do {
                                    let pending = try await parts.readers.read { snapshot throws(StoreFailure) in
                                        try ThreadHistoryWork.pending(in: snapshot)
                                    }.value
                                    threadPlan = ThreadHistoryPass(pending)
                                } catch {
                                    Log.search.error("history sync could not read its thread plan: \(cases: error)")
                                    return .retry(after: Self.firstRetry)
                                }
                            }
                            if let work = threadPlan?.next() {
                                if case .limited = parts.network.cost() { return .paused(.limitedConnection) }
                                let now = clock.elapsed()
                                if let failure = parts.board.read({ $0.threadFailures[work] }),
                                   failure.count >= Self.failureLimit || failure.due > now {
                                    continue
                                }
                                let interval: Duration
                                switch HistoryFetchPace.of(parts.power.reading()) {
                                case .paused(let reason): return .paused(reason)
                                case .every(let pause): interval = pause
                                }
                                guard await waitForTurn(interval: interval) else { return .cancelled }
                                parts.board.update { $0.inFlight.insert(work.room); $0.state = .running }
                                let result = await parts.paging(.threadHistory(work))
                                let finishedAt = clock.elapsed()
                                parts.board.update { memory in
                                    memory.inFlight.remove(work.room)
                                    if let result { memory.record(result, of: work, at: finishedAt) }
                                }
                                guard let result else { return .cancelled }
                                if case .paged(let report) = result, report.stop != .noProgress {
                                    // Try the next persisted gap (or next page) after the other threads in this pass.
                                    threadPlan?.continuing.append(work)
                                }
                                continue
                            }
                            if let threadPlan {
                                let now = clock.elapsed()
                                let due = parts.board.read { memory in
                                    threadPlan.candidates.compactMap { work -> Duration? in
                                        guard let failure = memory.threadFailures[work], failure.count < Self.failureLimit else { return nil }
                                        return failure.due
                                    }.min()
                                }
                                if let due { return .retry(after: max(.zero, due - now)) }
                            }
                        }
                        return stop
                    case .stop:
                        break
                    }
                }
                if leaseEnded, running == 0 {
                    return .cancelled
                }
                guard let outcome = await group.next() else {
                    return .cancelled
                }
                running -= 1
                let now = clock.elapsed()
                // The lease ended (the page answered nil): start nothing more, and let the pages already on the wire
                // finish, so none is asked twice.
                leaseEnded =
                    parts.board.update { memory -> Bool in
                        memory.inFlight.remove(outcome.room)
                        guard let result = outcome.result else {
                            return true
                        }
                        memory.record(result, of: outcome.room, at: now)
                        return false
                    } || leaseEnded
                if !leaseEnded {
                    await askForMembers()
                }
            }
        }
        parts.board.update { memory in
            memory.inFlight = []
            switch stop {
            case .finished: memory.state = .complete
            case .retry(let after): memory.state = .retrying(after: after)
            case .paused(.lowPowerMode): memory.state = .paused(.lowPowerMode)
            case .paused(.lowBattery): memory.state = .paused(.lowBattery)
            case .paused(.diskAlmostFull): memory.state = .paused(.diskAlmostFull)
            case .paused(.limitedConnection): memory.state = .paused(.limitedConnection)
            case .cancelled: break
            }
        }
        return stop
    }

    /// The next page to start, or why none can start now.
    private func nextStart() async -> HistoryFetchStart {
        let interval: Duration
        switch HistoryFetchPace.of(parts.power.reading()) {
        case .paused(let reason):
            return .stop(.paused(reason))
        case .every(let pause):
            interval = pause
        }
        if let free = parts.disk.freeBytes(), free < Self.diskFloor {
            return .stop(.paused(.diskAlmostFull))
        }
        let candidates: [HistoryFetchCandidate]
        do {
            candidates = try await parts.readers.read { snapshot throws(StoreFailure) in try HistoryFetchCandidates.read(in: snapshot) }.value
        } catch {
            Log.search.error("history fetch could not read its plan: \(cases: error)")
            return .stop(.retry(after: Self.firstRetry))
        }
        let now = clock.elapsed()
        let next = parts.board.read { memory -> RoomId? in
            HistoryFetchOrder.next(candidates, asked: memory.asked.filter { asked in candidates.contains { $0.room == asked } }) {
                memory.eligible($0, at: now)
            }
        }
        guard let room = next else {
            let due = parts.board.read { $0.nextRetry(among: candidates.map(\.room), after: now) }
            return .stop(due.map { .retry(after: $0 - now) } ?? .finished)
        }
        if case .limited = parts.network.cost(), let candidate = candidates.first(where: { $0.room == room }), !candidate.needsRecent,
            !parts.board.read({ $0.asked.contains(room) })
        {
            return .stop(.paused(.limitedConnection))
        }
        parts.board.update { memory in
            memory.asked.removeAll { asked in !candidates.contains { $0.room == asked } }
            memory.inFlight.insert(room)
            memory.state = .running
        }
        return .start(room, interval: interval)
    }

    /// Asks for the member lists of conversations whose list is partial once no conversation still waits for its recent
    /// messages, most recently active first, keeping at most `memberLoadLimit` loadings live (those the store shows
    /// live, or asked in the last few seconds and not yet imported); a room asked is not asked again for
    /// `memberAskInterval`.
    private func askForMembers() async {
        guard let load = parts.loadMembers else {
            return
        }
        let reading: (plan: HistoryMemberPlan, recentLeft: Bool)
        do {
            reading = try await parts.readers.read { snapshot throws(StoreFailure) in
                (try HistoryMemberPlan.read(in: snapshot), try HistoryFetchCandidates.read(in: snapshot).contains { $0.needsRecent })
            }.value
        } catch {
            Log.search.error("history sync could not read its member plan: \(cases: error)")
            return
        }
        guard !reading.recentLeft else {
            return
        }
        let now = clock.elapsed()
        let rooms = parts.board.update { memory -> [RoomId] in
            memory.memberAsked = memory.memberAsked.filter { now - $0.value < Self.memberAskInterval }
            let justAsked = memory.memberAsked.values.filter { now - $0 < .seconds(5) }.count
            let budget = Self.memberLoadLimit - max(reading.plan.live, justAsked)
            guard budget > 0 else {
                return []
            }
            let chosen = Array(reading.plan.partial.filter { memory.memberAsked[$0] == nil }.prefix(budget))
            for room in chosen {
                memory.memberAsked[room] = now
            }
            return chosen
        }
        for room in rooms {
            await load(room)
        }
    }

    /// Waits out the pace since the last page start and any active call; records the start.
    private func waitForTurn(interval: Duration) async -> Bool {
        await parts.board.untilNoCall()
        let last = parts.board.read { $0.lastStart }
        if let last {
            let due = last + interval
            let now = clock.elapsed()
            if due > now {
                do {
                    try await clock.sleep(for: due - now)
                } catch {
                    return false
                }
            }
        }
        if Task.isCancelled {
            return false
        }
        let start = clock.elapsed()
        parts.board.update { $0.lastStart = start }
        return true
    }
}

/// Visits every known thread once per round, keeping only the roots that still have pages in the next round.
private struct ThreadHistoryPass {
    let candidates: [ThreadHistoryWork]
    private var remaining: ArraySlice<ThreadHistoryWork>
    var continuing: [ThreadHistoryWork] = []

    init(_ candidates: [ThreadHistoryWork]) {
        self.candidates = candidates
        remaining = candidates[...]
    }

    mutating func next() -> ThreadHistoryWork? {
        if remaining.isEmpty {
            remaining = continuing[...]
            continuing = []
        }
        return remaining.popFirst()
    }
}

/// What the plan says next.
private enum HistoryFetchStart {
    /// Start a page of this room after the pace's interval.
    case start(RoomId, interval: Duration)
    /// No page can start now.
    case stop(HistoryFetchStop)
}

/// One page's end: its room and what the controller answered (nil once the lease ended).
struct HistoryPageOutcome: Sendable {
    /// The room.
    let room: RoomId
    /// The answer.
    let result: PaginationResult?
}

/// What the fetch works with: the lease's readers and pagination, the power source, the free disk, the clocks and the
/// progress board.
package struct HistoryFetchParts: Sendable {
    /// Snapshots for the plan.
    let readers: ReaderPool
    /// The lease's pagination controller's `paginate`; nil once the lease ended.
    let paging: @Sendable (PaginationDemand) async -> PaginationResult?
    /// Battery and Low Power Mode.
    let power: any HistoryFetchPower
    /// Free space on the account's volume.
    let disk: any HistoryFetchDisk
    /// Whether the connection is limited.
    let network: any HistoryFetchNetwork
    /// The clocks.
    let time: TimeSource
    /// The live state the progress page reads.
    let board: HistorySyncBoard
    /// Asks for a room's whole member list (`sync.loadMembers` through the account's commands); nil asks for none.
    let loadMembers: (@Sendable (RoomId) async -> Void)?

    /// Parts from their pieces; `board` defaults to a new one over `readers`.
    package init(
        readers: ReaderPool, paging: @escaping @Sendable (PaginationDemand) async -> PaginationResult?, power: any HistoryFetchPower,
        disk: any HistoryFetchDisk, network: any HistoryFetchNetwork = UnlimitedHistoryFetchNetwork(), time: TimeSource, board: HistorySyncBoard? = nil,
        loadMembers: (@Sendable (RoomId) async -> Void)? = nil
    ) {
        self.network = network
        self.loadMembers = loadMembers
        self.readers = readers
        self.paging = paging
        self.power = power
        self.disk = disk
        self.time = time
        self.board = board ?? HistorySyncBoard(readers: readers, running: true)
    }
}

/// Why `drain()` stopped.
package enum HistoryFetchStop: Sendable, Equatable {
    /// No room has a gap it may page: every joined room is complete, or its gap is `unavailable`, or it failed six times
    /// in a row. The fetch holds no timer.
    case finished
    /// Paused for power; the next commit or condition change asks again.
    case paused(HistoryFetchPauseReason)
    /// Only rooms waiting out a failure's backoff are left; the earliest is due after this long.
    case retry(after: Duration)
    /// The task was cancelled.
    case cancelled
}
