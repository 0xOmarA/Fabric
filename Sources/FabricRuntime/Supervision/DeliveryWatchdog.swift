package import FabricAPI
package import FabricCore
package import FabricSync
internal import Synchronization
internal import os

/// The watchdog of one owned account's sync loop (PN 1.10.2, backbone 6.4): byte-aware liveness on awake time,
/// the restart of a silent request, and `syncStalled`, `serverResponsesUnreadable`, catch-up progress and a full
/// disk that blocks the engine (`storageUnavailable(.full)`) for the health model.
///
/// It sees the loop through two adapters the account runtime wires into the sync engine: `SyncWatch` (the engine's
/// `SyncObserver`: bytes, commits, completions, activity and health) and `WatchedSender` (the engine's sender:
/// every request's timeout profile, which sets the deadline the silence is measured against). `watch()` runs as a
/// child of the account runtime: it re-evaluates on every report and when a restart can next become due, reports
/// health changes to the board, and raises `restartRequested`, which the supervisor of the sync loop waits on.
/// State is a mutex-guarded value because the engine reports synchronously.
///
/// ```swift
/// let watchdog = DeliveryWatchdog(account: key, board: board, time: time)
/// let parts = SyncEngineParts(..., sender: WatchedSender(base: coordinator, watchdog: watchdog), ...,
///                             observer: SyncWatch(watchdog: watchdog, liveness: liveness, freshness: freshness), ...)
/// group.addTask { await watchdog.watch() }
/// ```
package final class DeliveryWatchdog: Sendable {
    /// How often the verdict is re-read while nothing reports (the stall state changes with time); a catch-up state that
    /// changes with time is re-read at its own instant (`SyncLivenessModel.nextHealthReading`).
    package static let checkInterval: Duration = .seconds(30)

    /// The account.
    package let account: AccountKey
    /// Where health goes.
    private let board: HealthBoard
    /// The awake clock.
    private let awake: OpenedClock
    /// The liveness model and the engine's last reported health.
    private let state: Mutex<WatchdogState>
    /// Woken by every report.
    private let reported = WakeSignal()
    /// Advanced by every restart the watchdog requests.
    private let restarts = WakeSignal()

    /// A watchdog for `account` reporting to `board`, measuring on `time`'s suspending clock, whose waits are tracked
    /// waits of `time`'s activity.
    package init(account: AccountKey, board: HealthBoard, time: TimeSource) {
        self.account = account
        self.board = board
        let clock = OpenedClock.suspending(of: time)
        self.awake = clock
        state = Mutex(WatchdogState(model: SyncLivenessModel(at: clock.elapsed())))
    }

    /// Runs until cancelled: evaluates after every report and at every possible restart instant, publishing health
    /// changes and requesting restarts.
    package func watch() async {
        var published = PublishedHealth.none
        var publishedStorage = StorageWrites.writable
        while !Task.isCancelled {
            let generation = reported.generation
            let now = awake.elapsed()
            let (verdict, unreadable, next, healthNext, storage) = state.withLock { state in
                (
                    state.model.verdict(at: now), state.unreadable, state.model.nextRestartReading(after: now),
                    state.model.nextHealthReading(after: now), state.storage
                )
            }
            if storage != publishedStorage {
                await publish(storage)
                publishedStorage = storage
            }
            if case .restart = verdict.restart {
                Log.sync.fault("sync loop silent for twice its deadline of awake time; restarting it")
                state.withLock { $0.model.restarted(at: now) }
                restarts.notify()
            }
            let health = PublishedHealth(verdict.health, unreadable: unreadable)
            if health != published {
                await publish(health)
                published = health
            }
            let wake = [next, healthNext].compactMap { $0 }.reduce(now + Self.checkInterval, min)
            await wait(since: generation, until: wake)
        }
    }

    /// The number of restarts requested so far.
    package var restartGeneration: Int {
        restarts.generation
    }

    /// Returns once a restart beyond `generation` is requested, or the calling task is cancelled.
    package func restartRequested(since generation: Int) async {
        await restarts.wait(since: generation)
    }

    /// The number of reports so far (bytes, commits, completions, activity).
    package var reportGeneration: Int {
        reported.generation
    }

    /// Returns once a report beyond `generation` arrived, or the calling task is cancelled.
    package func waitForReport(since generation: Int) async {
        await reported.wait(since: generation)
    }

    /// The path changed.
    package func pathChanged(_ availability: PathAvailability) {
        let now = awake.elapsed()
        state.withLock { $0.model.pathChanged(availability, at: now) }
        reported.notify()
    }

    /// The verdict now (diagnostics and tests).
    package var verdict: LivenessVerdict {
        let now = awake.elapsed()
        return state.withLock { $0.model.verdict(at: now) }
    }

    /// Applies one report from the engine at the current awake reading.
    fileprivate func record(_ report: @Sendable (inout WatchdogState, Duration) -> Void) {
        let now = awake.elapsed()
        state.withLock { report(&$0, now) }
        reported.notify()
    }

    /// Reports a changed health to the board.
    private func publish(_ health: PublishedHealth) async {
        switch health {
        case .none, .progressing:
            await board.report(.clear, from: .sync, account: account)
            await board.reportCatchUp(.notCatchingUp, account: account)
        case .catchingUp(let progress):
            await board.report(.clear, from: .sync, account: account)
            await board.reportCatchUp(.catchingUp(progress), account: account)
        case .stalled:
            await board.reportCatchUp(.notCatchingUp, account: account)
            await board.report(.problem(.syncStalled), from: .sync, account: account)
        case .unreadable:
            await board.reportCatchUp(.notCatchingUp, account: account)
            await board.report(.problem(.serverResponsesUnreadable), from: .sync, account: account)
        }
    }

    /// Reports whether the engine can write its batches to the board, as the ownership source's storage problem
    /// (the source a loop that stops for storage reports from, `LoopSupervisor`): a full disk is `storageUnavailable`
    /// until a segment commits again (backbone 5.2 `diskFull`: "visible"; C15). A transient failure is retried by the
    /// engine and reported by no one here.
    private func publish(_ storage: StorageWrites) async {
        switch storage {
        case .blockedFull: await board.report(.problem(.storageUnavailable(.full)), from: .ownership, account: account)
        case .writable: await board.report(.clear, from: .ownership, account: account)
        }
    }

    /// Waits for a report after `generation` or until the awake clock reads `reading`.
    private func wait(since generation: Int, until reading: Duration) async {
        _ = await awake.wait(until: ClockReading(sinceOrigin: reading), or: reported, since: generation)
    }
}

/// The sync engine's `SyncObserver` as the runtime sees it (backbone 6.4: the runtime adapts the observer to the
/// supervisor's liveness): received bytes, committed units and completed requests are progress; backoff and
/// blocking are waits between requests; the engine's health becomes `serverResponsesUnreadable`. The engine's
/// freshness, its health and its committed units also go to the lease's `AccountFreshness`, which adds the path and
/// the coordinator's reach of the homeserver and reports to the app's freshness board (ES 1.8.3, CR-W13-164,
/// CR-W13-169).
package struct SyncWatch: SyncObserver {
    /// The watchdog.
    private let watchdog: DeliveryWatchdog
    /// Where every unit of progress is also counted (the supervisor's reporter of the current loop run).
    private let liveness: LivenessReporter
    /// The lease's freshness reporter, shared by every run of the lease.
    private let stream: AccountFreshness

    /// An observer feeding `watchdog`, `liveness` and `freshness`.
    package init(watchdog: DeliveryWatchdog, liveness: LivenessReporter, freshness: AccountFreshness) {
        self.watchdog = watchdog
        self.liveness = liveness
        stream = freshness
    }

    /// Backoff and blocking are waits between requests; polling and applying are reported by the request's own
    /// start and completion.
    package func activity(_ activity: SyncActivity) {
        switch activity {
        case .blocked(.storage(.full)):
            watchdog.record { state, now in
                state.model.idle(at: now)
                state.storage = .blockedFull
            }
        case .backingOff, .blocked:
            watchdog.record { state, now in state.model.idle(at: now) }
        case .polling, .applying:
            break
        }
    }

    /// A unit of progress; a committed unit is also a server answer for the stream's freshness.
    package func progressed(_ progress: SyncProgress) {
        switch progress {
        case .segmentCommitted:
            watchdog.record { state, now in
                state.model.segmentCommitted(at: now)
                state.storage = .writable
            }
            stream.answerCommitted()
        case .requestCompleted:
            watchdog.record { state, now in state.model.requestCompleted(at: now) }
        case .responseBytes:
            watchdog.record { state, now in state.model.responseBytes(at: now) }
        }
        liveness.progressed()
    }

    /// The engine's health: unreadable responses are a problem until a response is read again, and server trouble
    /// shows on the stream's standing until the engine is healthy again (CR-W13-169).
    package func health(_ health: SyncHealth) {
        let unreadable: EngineReadability =
            switch health {
            case .unreadableResponses: .unreadable
            case .healthy, .serverTrouble, .resourceLimited: .readable
            }
        watchdog.record { state, _ in state.unreadable = unreadable }
        stream.healthChanged(health)
    }

    /// The engine's freshness goes to the lease's reporter, not the watchdog: the window reads it, the health model
    /// does not.
    package func freshness(_ freshness: StreamFreshness) {
        stream.engineReported(freshness)
    }

    /// The bootstrap job's standing goes to the lease's reporter, for the footer.
    package func bootstrap(_ standing: SnapshotStanding) {
        stream.bootstrapReported(standing)
    }
}

/// The sync engine's sender as the watchdog sees it: every `/sync` request's timeout profile starts a new expectation
/// (its first-byte deadline, then its idle deadline). The engine's other reads through the same sender (the joined
/// rooms reconciliation, bootstrap chunks) are not the watched request and leave the expectation alone. Requests
/// themselves are passed through unchanged.
package struct WatchedSender: RequestSender {
    /// The coordinator.
    private let base: any RequestSender
    /// The watchdog.
    private let watchdog: DeliveryWatchdog
    /// Runs before every request (the agent's check of `app.lock`, backbone 3.3).
    private let beforeRequest: @Sendable () -> Void

    /// A sender over `base` reporting to `watchdog`, calling `beforeRequest` before each request.
    package init(base: any RequestSender, watchdog: DeliveryWatchdog, beforeRequest: @escaping @Sendable () -> Void = {}) {
        self.base = base
        self.watchdog = watchdog
        self.beforeRequest = beforeRequest
    }

    /// Reports the start of a `/sync` request, then sends.
    package func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        beforeRequest()
        started(endpoint)
        return try await base.send(endpoint, scope: scope, options: options)
    }

    /// Reports the start of a `/sync` request, then reads.
    package func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        beforeRequest()
        started(endpoint)
        return try await base.read(endpoint, scope: scope, options: options)
    }

    /// Starts the watchdog's expectation for `endpoint` when it is the watched `/sync` request.
    private func started<E: Endpoint>(_ endpoint: E) {
        guard E.rateClass == .sync else {
            return
        }
        let profile = endpoint.timeout
        watchdog.record { state, now in state.model.requestStarted(profile, at: now) }
    }
}

/// The watchdog's mutable state.
struct WatchdogState: Sendable {
    /// The liveness model.
    var model: SyncLivenessModel
    /// Whether the engine reports unreadable responses.
    var unreadable = EngineReadability.readable
    /// Whether the engine's batches can be written: blocked by a full disk until a segment commits again.
    var storage = StorageWrites.writable
}

/// Whether the engine's batches reach the store (backbone 5.2).
enum StorageWrites: Sendable, Equatable {
    /// The last write committed, or none failed yet.
    case writable
    /// A batch could not be written because the disk is full; the engine waits and retries.
    case blockedFull
}

/// Whether the engine can read the server's responses (backbone 2.7).
enum EngineReadability: Sendable, Equatable {
    /// Responses are read.
    case readable
    /// Five identical responses could not be read.
    case unreadable
}

/// The health last published, so only changes reach the board.
private enum PublishedHealth: Sendable, Equatable {
    /// Nothing published yet.
    case none
    /// Healthy.
    case progressing
    /// Catching up.
    case catchingUp(CatchUpProgress)
    /// `syncStalled`.
    case stalled
    /// `serverResponsesUnreadable`.
    case unreadable

    /// The health a verdict and the engine's readability imply; a stall outranks unreadable responses (PN 1.10.1).
    init(_ health: WatchedHealth, unreadable: EngineReadability) {
        switch (health, unreadable) {
        case (.stalled, _): self = .stalled
        case (_, .unreadable): self = .unreadable
        case (.catchingUp(let progress), .readable): self = .catchingUp(progress)
        case (.progressing, .readable): self = .progressing
        }
    }
}
