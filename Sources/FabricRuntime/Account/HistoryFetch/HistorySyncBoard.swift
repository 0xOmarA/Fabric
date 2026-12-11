package import FabricCore
package import FabricStore
internal import FabricSync
internal import Synchronization

/// The history sync's live state for one account, shared by the sync (`HistoryFetch`), which writes it, and the
/// Settings page and window status, which read it as a `HistorySyncProgressSource`. It lives as long as the account's
/// runtime; what it remembers (failures, asked rooms) is in this process only: where each conversation stands is its
/// stored gaps.
///
/// ```swift
/// let board = HistorySyncBoard(readers: runtime.readers, running: true)
/// board.retry(room)   // the page's Retry
/// ```
package final class HistorySyncBoard: HistorySyncProgressSource {
    /// Snapshots for the progress.
    private let readers: ReaderPool
    /// The live state.
    private let memory: Mutex<HistoryFetchMemory>
    /// Ticks to the page.
    private let ticks = TrackedFanOut<Void>(buffering: .bufferingNewest(1))
    /// Ticks to the sync's loop (a Retry or an ask wakes it).
    private let wakes = TrackedFanOut<Void>(buffering: .bufferingNewest(1))
    /// Whether a call is active in this account (`setCallActive`).
    private let call = Mutex(false)
    /// Moves when a call ends.
    private let callEnded = WakeSignal()

    /// A board over `readers`; `running` false reports `.off` (the sync does not run in this process).
    package init(readers: ReaderPool, running: Bool) {
        self.readers = readers
        memory = Mutex(HistoryFetchMemory(state: running ? .running : .off))
    }

    /// The progress now.
    package func progress() async throws(StoreFailure) -> HistorySyncProgress {
        let live = memory.withLock { $0.live() }
        return try await readers.read { snapshot throws(StoreFailure) in try HistorySyncProgressReading.read(live: live, in: snapshot) }.value
    }

    /// One element per possible change.
    package func changes() -> TrackedStream<Void> {
        ticks.subscribe()
    }

    /// Clears `room`'s failure and puts it first.
    package func retry(_ room: RoomId) {
        memory.withLock { memory in
            memory.failures[room] = nil
            memory.threadFailures = memory.threadFailures.filter { $0.key.room != room }
            memory.ask(room)
        }
        wakes.publish(())
        ticks.publish(())
    }

    /// Puts `room` first until it is complete, without clearing a failure (a gap on screen, a search's scope).
    package func ask(_ room: RoomId) {
        memory.withLock { $0.ask(room) }
        wakes.publish(())
    }

    /// Records whether a call is active in this account (the app's calls report every change). While one is, the sync
    /// starts no page, so a call never shares the connection or the processor with history; the page keeps saying
    /// "running" (a call is short).
    package func setCallActive(_ active: Bool) {
        let ended = call.withLock { current -> Bool in
            defer { current = active }
            return current && !active
        }
        if ended {
            callEnded.notify()
        }
    }

    /// Returns once no call is active, or the calling task is cancelled.
    package func untilNoCall() async {
        while true {
            let generation = callEnded.generation
            if !call.withLock({ $0 }) || Task.isCancelled {
                return
            }
            await callEnded.wait(since: generation)
        }
    }

    /// Wakes for the sync's loop: a Retry or an ask.
    package func wakeups() -> TrackedStream<Void> {
        wakes.subscribe()
    }

    /// Runs `body` on the live state and tells the page.
    func update<Result: Sendable>(_ body: (inout HistoryFetchMemory) -> Result) -> Result {
        let result = memory.withLock { body(&$0) }
        ticks.publish(())
        return result
    }

    /// Reads the live state.
    func read<Result: Sendable>(_ body: (HistoryFetchMemory) -> Result) -> Result {
        memory.withLock { body($0) }
    }

    /// Ends both streams (the lease ended).
    package func finish() {
        ticks.finish()
        wakes.finish()
    }
}

/// What the sync remembers in this process: its state, rooms asked for, failures, pages in flight, the last start.
struct HistoryFetchMemory: Sendable {
    /// What the sync is doing.
    var state: HistorySyncState
    /// Rooms asked for, in the order asked.
    var asked: [RoomId] = []
    /// Consecutive failures, when the room may be asked again, and the last failure's reason.
    var failures: [RoomId: HistoryFetchFailures] = [:]
    var threadFailures: [ThreadHistoryWork: HistoryFetchFailures] = [:]
    /// Rooms with a page in flight.
    var inFlight: Set<RoomId> = []
    /// Thread pages can share a room, but never the same root.
    var threadInFlight: Set<ThreadHistoryWork> = []
    /// When the last page started (awake time).
    var lastStart: Duration?
    /// Rooms whose member list the sync asked for, and when (awake time).
    var memberAsked: [RoomId: Duration] = [:]

    /// Whether `room` may be paged at `now`: not in flight, and not failing or past its backoff.
    func eligible(_ room: RoomId, at now: Duration) -> Bool {
        guard !inFlight.contains(room) else {
            return false
        }
        guard let failure = failures[room] else {
            return true
        }
        return failure.count < HistoryFetch.failureLimit && failure.due <= now
    }

    func eligible(_ thread: ThreadHistoryWork, at now: Duration) -> Bool {
        guard let failure = threadFailures[thread] else { return true }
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

    /// Asks for `room` first.
    mutating func ask(_ room: RoomId) {
        if !asked.contains(room) {
            asked.append(room)
        }
    }

    /// Records what a page of `room` did.
    mutating func record(_ result: PaginationResult, of room: RoomId, at now: Duration) {
        switch result {
        case .paged, .nothingToFill, .unavailable:
            failures[room] = nil
        case .failing(_, let failure), .threadFailing(_, let failure), .threadNotStarted(let failure):
            fail(room, .of(failure), at: now)
        case .storeFailed:
            fail(room, .storage, at: now)
        case .focused, .focusedDate:
            fail(room, .repeatedlyFailed(.localFault), at: now)
        }
    }

    mutating func record(_ result: PaginationResult, of thread: ThreadHistoryWork, at now: Duration) {
        let failure: HistorySyncFailure
        switch result {
        case .paged(let report) where report.stop == .noProgress:
            failure = .serverGaveNothing
        case .threadFailing(_, let cause), .threadNotStarted(let cause), .failing(_, let cause):
            failure = .of(cause)
        case .storeFailed:
            failure = .storage
        case .focused, .focusedDate:
            failure = .repeatedlyFailed(.localFault)
        case .paged, .nothingToFill, .unavailable:
            threadFailures[thread] = nil
            return
        }
        let count = (threadFailures[thread]?.count ?? 0) + 1
        let wait = min(HistoryFetch.firstRetry * Int(1 << min(count - 1, 10)), HistoryFetch.longestRetry)
        threadFailures[thread] = HistoryFetchFailures(count: count, due: now + wait, reason: failure)
    }

    /// Counts one more failure of `room`, waiting 30 s doubling to an hour.
    private mutating func fail(_ room: RoomId, _ reason: HistorySyncFailure, at now: Duration) {
        let count = (failures[room]?.count ?? 0) + 1
        let wait = min(HistoryFetch.firstRetry * Int(1 << min(count - 1, 10)), HistoryFetch.longestRetry)
        failures[room] = HistoryFetchFailures(count: count, due: now + wait, reason: reason)
    }

    /// What the progress reading needs.
    func live() -> HistorySyncLive {
        var failed = failures.filter { $0.value.count >= HistoryFetch.failureLimit }.mapValues(\.reason)
        for (thread, failure) in threadFailures where failure.count >= HistoryFetch.failureLimit {
            failed[thread.room] = failed[thread.room] ?? failure.reason
        }
        return HistorySyncLive(
            state: state, inFlight: inFlight.union(threadInFlight.map(\.room)),
            failed: failed)
    }
}

/// One room's consecutive failures.
struct HistoryFetchFailures: Sendable, Equatable {
    /// How many in a row.
    let count: Int
    /// When it may be asked again (awake time).
    let due: Duration
    /// The last one's reason.
    let reason: HistorySyncFailure
}

/// The sync's live state as the progress reading combines it with the store.
package struct HistorySyncLive: Sendable, Equatable {
    /// What the sync is doing.
    package let state: HistorySyncState
    /// Rooms with a page in flight.
    package let inFlight: Set<RoomId>
    /// Rooms that failed six times in a row, with the last reason.
    package let failed: [RoomId: HistorySyncFailure]

    /// Live state from its parts.
    package init(state: HistorySyncState, inFlight: Set<RoomId> = [], failed: [RoomId: HistorySyncFailure] = [:]) {
        self.state = state
        self.inFlight = inFlight
        self.failed = failed
    }
}

extension HistorySyncFailure {
    /// The failure a page's class means: a definitive refusal is `refused`, storage is `storage`, the rest repeat.
    static func of(_ failure: FailureClass) -> HistorySyncFailure {
        switch failure {
        case .permanent: .refused
        case .storageTransient, .storageFull, .storageFatal: .storage
        case .connectivity, .outcomeUnknown, .rateLimited, .serverTransient, .protocolViolation, .credentialsRejected, .sessionEnded, .needsUser,
            .ownershipLost, .localFault:
            .repeatedlyFailed(failure)
        }
    }
}
