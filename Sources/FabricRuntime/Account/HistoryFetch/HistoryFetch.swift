package import FabricCore
package import FabricStore
package import FabricSync
internal import os
internal import Synchronization

/// The history fetch for search (`docs/research/search-coverage.md` 2.2): pages every joined conversation's main
/// timeline back to its start, or to the oldest message the person may read, one page of 250 events at a time, so search
/// covers the whole history this Mac may read. Each page is placed as a scroll's page is (DC 7.4: decrypted and indexed
/// in the transaction that stores it), through the lease's own `PaginationController`, so the fetch and the window never
/// ask for the same room at once.
///
/// | Rule | How |
/// |------|-----|
/// | The server comes first | One request at a time; the coordinator holds a page for the server's whole `retry_after` after a 429 (`RateLimitGate`); before each page the fetch waits until none of the app's own requests is waiting or on the wire (`RequestCoordinator.untilForegroundQuiet`); at most four page starts a second, two on battery. |
/// | Order | `HistoryFetchOrder`: asked-for rooms, then age bands by use, then the least covered; a page at a time, re-planned after each. |
/// | Resumes | It keeps nothing of its own on disk: where each room stands is its stored gaps, and a page commits whole with its gap's tokens (DC 7.4), so after a quit or a crash the next page is the one after the last committed. |
/// | Ends | A room with no gap left is complete (`SearchedHistory.all`) and never planned again; a gap the controller made `unavailable` is never asked again. |
/// | Fails at a bounded pace | A room whose page fails waits 30 s, doubling to an hour; after six failures in a row it waits for the next launch. |
/// | Power | Low Power Mode or a low battery pause it; on battery it runs at half pace (`HistoryFetchPace`). |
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

    /// What the fetch works with.
    private let parts: HistoryFetchParts
    /// The awake clock of its pace and retries.
    private let clock: OpenedClock
    /// What it remembers in this process.
    private let memory = Mutex(HistoryFetchMemory())

    /// A fetch over `parts`.
    package init(parts: HistoryFetchParts) {
        self.parts = parts
        clock = OpenedClock.continuous(of: parts.time)
    }

    /// Moves `room` to the front of the fetch until it is complete ("Download Older Messages", a search's scope). It never
    /// adds a request: the fetch still sends one page at a time.
    package func ask(_ room: RoomId) {
        memory.withLock { memory in
            if !memory.asked.contains(room) {
                memory.asked.append(room)
            }
        }
    }

    /// Pages until no room can be paged now; returns why it stopped.
    package func drain() async -> HistoryFetchStop {
        while true {
            if Task.isCancelled {
                return .cancelled
            }
            let interval: Duration
            switch HistoryFetchPace.of(parts.power.reading()) {
            case .paused(let reason):
                return .paused(reason)
            case .every(let pause):
                interval = pause
            }
            let candidates: [HistoryFetchCandidate]
            do {
                candidates = try await parts.readers.read { snapshot throws(StoreFailure) in try HistoryFetchCandidates.read(in: snapshot) }.value
            } catch {
                Log.search.error("history fetch could not read its plan: \(cases: error)")
                return .finished
            }
            let now = clock.elapsed()
            let next = memory.withLock { memory -> RoomId? in
                memory.asked.removeAll { asked in !candidates.contains { $0.room == asked } }
                return HistoryFetchOrder.next(candidates, now: parts.serverNow(), asked: memory.asked) { memory.eligible($0, at: now) }
            }
            guard let room = next else {
                let due = memory.withLock { $0.nextRetry(among: candidates.map(\.room), after: now) }
                return due.map { .retry(after: $0 - now) } ?? .finished
            }
            guard await waitForTurn(interval: interval) else {
                return .cancelled
            }
            guard let result = await parts.paging(.historyFetch(room)) else {
                return .cancelled
            }
            let after = clock.elapsed()
            memory.withLock { $0.record(result, of: room, at: after) }
        }
    }

    /// Waits out the pace since the last page start, then until the app's own requests are done; records the start.
    private func waitForTurn(interval: Duration) async -> Bool {
        let last = memory.withLock { $0.lastStart }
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
        guard await parts.quiet() else {
            return false
        }
        let start = clock.elapsed()
        memory.withLock { $0.lastStart = start }
        return true
    }
}

/// What the fetch works with: the lease's readers and pagination, the coordinator's quiet signal, the power source, the
/// clocks.
package struct HistoryFetchParts: Sendable {
    /// Snapshots for the plan.
    let readers: ReaderPool
    /// The lease's pagination controller's `paginate`; nil once the lease ended.
    let paging: @Sendable (PaginationDemand) async -> PaginationResult?
    /// Returns once none of the app's own requests is waiting or on the wire; `false` when cancelled.
    let quiet: @Sendable () async -> Bool
    /// Battery and Low Power Mode.
    let power: any HistoryFetchPower
    /// The clocks.
    let time: TimeSource
    /// The homeserver's time now, for the age bands.
    let serverNow: @Sendable () -> ServerInstant

    /// Parts from their pieces.
    package init(
        readers: ReaderPool, paging: @escaping @Sendable (PaginationDemand) async -> PaginationResult?, quiet: @escaping @Sendable () async -> Bool,
        power: any HistoryFetchPower, time: TimeSource, serverNow: @escaping @Sendable () -> ServerInstant
    ) {
        self.readers = readers
        self.paging = paging
        self.quiet = quiet
        self.power = power
        self.time = time
        self.serverNow = serverNow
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

/// What the fetch remembers in this process: rooms asked for, failures, the last page start.
struct HistoryFetchMemory {
    /// Rooms asked for, in the order asked.
    var asked: [RoomId] = []
    /// Consecutive failures and when the room may be asked again.
    var failures: [RoomId: (count: Int, due: Duration)] = [:]
    /// When the last page started (awake time).
    var lastStart: Duration?

    /// Whether `room` may be paged at `now`.
    func eligible(_ room: RoomId, at now: Duration) -> Bool {
        guard let failure = failures[room] else {
            return true
        }
        return failure.count < HistoryFetch.failureLimit && failure.due <= now
    }

    /// The earliest due retry among `rooms` after `now`, if any room still may be retried in this process.
    func nextRetry(among rooms: [RoomId], after now: Duration) -> Duration? {
        rooms.compactMap { room -> Duration? in
            guard let failure = failures[room], failure.count < HistoryFetch.failureLimit, failure.due > now else {
                return nil
            }
            return failure.due
        }.min()
    }

    /// Records what a page of `room` did.
    mutating func record(_ result: PaginationResult, of room: RoomId, at now: Duration) {
        switch result {
        case .paged, .nothingToFill, .unavailable:
            failures[room] = nil
        case .failing, .storeFailed, .focused, .focusedDate, .threadFailing, .threadNotStarted:
            let count = (failures[room]?.count ?? 0) + 1
            let wait = min(HistoryFetch.firstRetry * Int(1 << min(count - 1, 10)), HistoryFetch.longestRetry)
            failures[room] = (count, now + wait)
        }
    }
}
