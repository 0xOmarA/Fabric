internal import FabricCore
package import FabricStore
internal import os

/// The per-frame application pipeline of one view model (ES 1.8.3; backbone 2.5, 6.6, Law 19, Law 21).
///
/// At a frame the query applies at most one ready result, drains all pending commits and starts
/// one off-main read and build if necessary. An idle conversation can start the first read on
/// wakeup. Further commits still batch behind it until a frame applies the result (BB-A8).
///
/// Results never go backwards (Law 19): changing the parameters starts a new generation and any result of an
/// older one is discarded when it arrives, and a result read at an older store version than the one shown is
/// discarded too (`staleQueryResultIsDiscarded`). A failed read is reported to the owner, which keeps showing what
/// it had; the next concerning commit or `refresh()` reads again.
///
/// ```swift
/// let query = LiveQuery(definition: RoomListDefinition(own: device), parameters: all, reader: pool, feed: feed, scheduler: scheduler)
/// query.start { [weak self] application in self?.applied(application) }
/// query.update(unread)      // a new generation
/// ```
package final class LiveQuery<Definition: LiveQueryDefinition>: FrameClient {
    /// What the query reads and builds.
    private let definition: Definition
    /// The reader hop.
    private let reader: any SnapshotReading
    private let feed: ChangeFeed
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The change-feed mailbox.
    private let subscription: ChangeSubscription
    /// The owner of the listener and job tasks.
    private let tasks: ModelTasks
    /// Where applications go, once started.
    private var delivery = Delivery<Definition.Output>.unconnected
    /// The parameters of the current generation.
    package private(set) var parameters: Definition.Parameters
    /// The current generation, raised by every parameter change.
    private var generation: UInt64 = 0
    /// The number of the last job started.
    private var lastJob: UInt64 = 0
    /// Whether the shown output may be out of date.
    private var demand = ReadDemand.needed
    /// A covered tab needs one local result and at most one pending invalidation.
    private var preparing = false
    private var listenerStarted = false
    private var readOnWake = false
    /// The job of the current generation that is running, if any.
    private var running = JobSlot.idle
    private var runningTask: ModelTask?
    /// The finished result waiting for the next frame.
    private var ready = ReadySlot<Definition.Output>.empty
    /// What was applied last.
    private var applied = AppliedMark.nothing
    /// The output the view shows, which builders diff against.
    private var shown: Prior<Definition.Output>
    /// Whether a frame has been asked for and not run yet.
    private var frameRequest = FrameRequest.idle
    /// Counts for tests and diagnostics.
    package private(set) var statistics = LiveQueryStatistics()
    /// Optional cache preparation on the read job. It cannot publish the result. Delivery
    /// still checks the generation and version and waits for a frame.
    var prepareForDisplay: (@MainActor (Definition.Output) async -> Void)?

    /// A query over `feed` that reads through `reader` and asks `scheduler` for frames. It subscribes at once, so
    /// no commit between construction and `start` is missed, and reads nothing until `start`. `shown` is what the view
    /// already shows (a warm room's last window), which the first build diffs against.
    package init(
        definition: Definition, parameters: Definition.Parameters, reader: any SnapshotReading, feed: ChangeFeed,
        scheduler: any FrameScheduling, shown: Prior<Definition.Output> = .nothingShown
    ) {
        tasks = ModelTasks(census: feed.census)
        self.definition = definition
        self.parameters = parameters
        self.reader = reader
        self.feed = feed
        self.scheduler = scheduler
        self.shown = shown
        subscription = feed.subscribe(definition.interest)
    }

    /// Reads a candidate while leaving the active query and its parameters alone.
    package func prepare(_ parameters: Definition.Parameters) async -> (Versioned<Definition.Output>, CommitLatch)? {
        let definition = definition
        let dirty = feed.latch { definition.touches($0.changes, parameters: parameters) }
        let result = await Self.execute(definition: definition, parameters: parameters, prior: .nothingShown, reader: reader)
        guard case .built(let value)? = result, !dirty.isSet, !Task.isCancelled else { return nil }
        return (value, dirty)
    }

    /// Connects the owner. A user-initiated opening can start its read before the next display refresh.
    /// With `readOnWake`, an incoming change to an idle view can do the same. Results still
    /// apply at a frame. A second call changes nothing. An immediate opening may bring
    /// an output for these exact parameters to verify against the new subscription's first snapshot.
    package func start(
        readImmediately: Bool = false, readOnWake: Bool = false, preparing: Bool = false,
        verifying opening: Versioned<Definition.Output>? = nil,
        _ deliver: @escaping (QueryApplication<Definition.Output>) -> Void
    ) {
        guard case .unconnected = delivery else {
            return
        }
        delivery = .connected(deliver)
        self.readOnWake = readOnWake
        if preparing { holdUpdates() } else { listen() }
        if readImmediately {
            startJob(verifying: opening)
        } else {
            requestFrame()
        }
    }

    /// A tab prepared in the background only needs a listener once it is shown.
    private func listen() {
        guard !listenerStarted else { return }
        listenerStarted = true
        let wakeups = subscription.wakeups
        tasks.spawn { [weak self] in
            for await _ in wakeups {
                guard let self else { return }
                if self.preparing {
                    self.collectChanges()
                } else if self.readOnWake, case .idle = self.frameRequest, case .idle = self.running, case .empty = self.ready {
                    self.readChanges()
                } else {
                    self.requestFrame()
                }
            }
        }
    }

    /// Keep the subscription, including any commits that raced with covering the tab.
    package func holdUpdates() {
        preparing = true
        subscription.coalesce { [definition, parameters] in
            definition.touches($0.changes, parameters: parameters)
        }
    }

    /// Whether the last application was in this generation with no new read or result pending.
    private var settled: Bool {
        guard case .satisfied = demand, case .idle = running, case .empty = ready,
            case .version(let current, _) = applied, current == generation else { return false }
        return true
    }

    /// A commit can already be queued before the listener requests its read.
    var hasCurrentOutput: Bool { settled && !subscription.hasPendingRecords }

    /// openPrepared drains any commits that raced with putting the current snapshot aside.
    func holdCurrentOutput() -> Bool {
        guard settled else { return false }
        holdUpdates()
        return true
    }

    /// Resume live updates, checking for pending changes before revealing any content.
    package func openPrepared() -> Bool {
        preparing = false
        subscription.coalesce(whileHidden: nil)
        listen()
        return refreshPrepared()
    }

    /// Coalesce a burst of history writes into one read. A commit may already be in
    /// the mailbox even if the listener has not run. Return false when the owner
    /// must drop its old content. A clean read in progress can finish normally.
    package func refreshPrepared() -> Bool {
        collectChanges()
        guard case .needed = demand else { return true }
        generation &+= 1
        runningTask?.cancel()
        shown = .nothingShown
        startJob()
        return false
    }

    /// Switches to a new generation. A user-initiated switch can start its read before the next display refresh.
    /// Results from older generations are discarded when they arrive.
    package func update(_ parameters: Definition.Parameters, readImmediately: Bool = false) {
        guard parameters != self.parameters else {
            return
        }
        self.parameters = parameters
        if preparing { holdUpdates() }
        generation &+= 1
        demand = .needed
        runningTask?.cancel()
        if readImmediately {
            startJob()
        } else {
            requestFrame()
        }
    }

    /// Reads again at the next frame though no commit asked for it (after a failure, on activation).
    package func refresh() {
        demand = .needed
        requestFrame()
    }

    /// Reads again in a new generation with the same parameters: a read that started before this call is discarded
    /// when it ends, so the next application reflects every commit made before the call (an owner that must know what
    /// a commit it was told of brought, not what an earlier read still in flight saw).
    package func rereadFromNow() {
        generation &+= 1
        demand = .needed
        runningTask?.cancel()
        requestFrame()
    }

    /// The number of tasks the query still owns (its listener and running jobs; tests check it returns to zero).
    package var runningTasks: Int {
        tasks.count
    }

    /// Returns once the query owns at most `limit` tasks, re-checked as each task returns (at once when it already
    /// does), or when the calling task is cancelled: a test that let held reads go on waits here for them to be handed
    /// back, an event the query's own tasks report, instead of yielding until a count falls.
    @discardableResult
    package func untilRunning(atMost limit: Int) async -> TasksWaitEnd {
        await tasks.untilRunning(atMost: limit)
    }

    /// The store version the shown output was read at, so a caller can tell whether what is shown reflects a commit
    /// it knows of (a test waiting for the read a commit asked for, rather than for any application).
    package var shownVersion: ShownVersion {
        switch applied {
        case .nothing: .nothing
        case .version(_, let version): .read(version)
        }
    }

    /// One frame: apply the ready result, drain the mailbox, start a read when something concerns the query.
    package func frame(_ tick: FrameTick) {
        frameRequest = .idle
        statistics.frames += 1
        if case .result(let result) = ready {
            ready = .empty
            if accepts(result) {
                apply(result, at: tick)
            } else {
                statistics.discardedResults += 1
            }
        }
        readChanges()
    }

    /// A busy query leaves the work to its frame, so a burst cannot keep launching reads
    /// or overwrite a pending diff before it has been displayed.
    private func readChanges() {
        collectChanges()
        if case .needed = demand, mayStartJob, !preparing || lastJob == 0 {
            startJob()
        }
    }

    /// A held subscription hands back at most one matching record.
    private func collectChanges() {
        let records = subscription.drain()
        statistics.recordsDrained += records.count
        if records.contains(where: { definition.touches($0.changes, parameters: parameters) }) {
            demand = .needed
        }
    }

    /// Whether a job of the current generation may start: none of it runs (an older generation's may).
    private var mayStartJob: Bool {
        switch running {
        case .idle: true
        case .running(let ticket): ticket.generation != generation
        }
    }

    /// Whether `result` may replace what is shown: it belongs to the current generation and was not read at an
    /// older store version than the output it replaces.
    private func accepts(_ result: QueryResult<Definition.Output>) -> Bool {
        guard result.ticket.generation == generation else {
            return false
        }
        guard case .built(let built) = result.outcome, case .version(let appliedGeneration, let version) = applied,
            appliedGeneration == generation
        else {
            return true
        }
        return built.version >= version
    }

    /// Hands `result` to the owner: one application of this frame.
    private func apply(_ result: QueryResult<Definition.Output>, at tick: FrameTick) {
        let interval = Signposts.begin(.uiApply)
        defer { interval.end() }
        statistics.applications += 1
        statistics.lastApplication = .frame(tick)
        switch result.outcome {
        case .built(let built):
            applied = .version(result.ticket.generation, built.version)
            shown = .shown(built.value)
            hand(.output(built.value, version: built.version))
        case .failed(let failure):
            statistics.failedReads += 1
            Log.ui.error("a view-model read failed: \(cases: failure)")
            hand(.failure(failure))
        }
    }

    /// Gives an application to the connected owner.
    private func hand(_ application: QueryApplication<Definition.Output>) {
        switch delivery {
        case .connected(let deliver): deliver(application)
        case .unconnected: break
        }
    }

    /// Starts one off-main read and build of the current generation.
    private func startJob(verifying opening: Versioned<Definition.Output>? = nil) {
        lastJob &+= 1
        let ticket = JobTicket(generation: generation, number: lastJob)
        running = .running(ticket)
        demand = .satisfied
        statistics.readsStarted += 1
        let definition = definition
        let parameters = parameters
        let prior = shown
        let reader = reader
        runningTask = tasks.spawnCancellable { [weak self] in
            guard !Task.isCancelled else { return }
            let outcome = await Self.execute(definition: definition, parameters: parameters, prior: prior, reader: reader, verifying: opening)
            if case .built(let result)? = outcome, self?.generation == ticket.generation, !Task.isCancelled {
                await self?.prepareForDisplay?(result.value)
            }
            self?.finish(ticket, outcome)
        }
    }

    /// Takes a job's outcome: a result of the current generation waits for the next frame, an older one is
    /// discarded at once. Either way a frame is asked for, so a read the finished job held back starts there.
    private func finish(_ ticket: JobTicket, _ outcome: QueryOutcome<Definition.Output>?) {
        if case .running(let current) = running, current == ticket {
            running = .idle
            runningTask = nil
        }
        guard ticket.generation == generation, let outcome else {
            statistics.discardedResults += 1
            requestFrame()
            return
        }
        ready = .result(QueryResult(ticket: ticket, outcome: outcome))
        requestFrame()
    }

    /// Asks the scheduler for one frame unless one is already asked for.
    private func requestFrame() {
        guard case .idle = frameRequest else {
            return
        }
        frameRequest = .pending
        scheduler.requestFrame(for: self)
    }

    /// One reader hop and the build, on the global concurrent executor, never on the main actor (backbone 6.2).
    @concurrent private nonisolated static func execute(
        definition: Definition, parameters: Definition.Parameters, prior: Prior<Definition.Output>, reader: any SnapshotReading,
        verifying opening: Versioned<Definition.Output>? = nil
    ) async -> QueryOutcome<Definition.Output>? {
        do throws(StoreFailure) {
            let page = try await reader.read { snapshot throws(StoreFailure) -> Definition.Page? in
                guard !Task.isCancelled, opening?.version != snapshot.version else { return nil }
                return try definition.read(parameters, prior: prior, in: snapshot)
            }
            guard !Task.isCancelled else { return nil }
            if let opening, opening.version == page.version { return .built(opening) }
            guard let value = page.value else { return nil }
            let output = definition.build(value, parameters: parameters, prior: prior)
            return .built(Versioned(value: output, version: page.version))
        } catch {
            return .failed(error)
        }
    }
}

/// What a live query hands its owner at a frame.
nonisolated package enum QueryApplication<Output: Sendable>: Sendable {
    /// A new output, read at `version`.
    case output(Output, version: StoreVersion)
    /// The read failed; the owner keeps showing what it had.
    case failure(StoreFailure)
}

/// Counts of one live query, so tests check the per-frame rules with numbers (BB-A8, PERF-07, Law 19).
nonisolated package struct LiveQueryStatistics: Sendable, Equatable {
    /// Frames the query ran.
    package var frames = 0
    /// Results applied (at most one per frame by construction).
    package var applications = 0
    /// Applications that reported a failed read.
    package var failedReads = 0
    /// Reader hops started.
    package var readsStarted = 0
    /// Results dropped because a newer generation or store version was already current.
    package var discardedResults = 0
    /// Commit records drained from the mailbox.
    package var recordsDrained = 0
    /// The frame of the last application.
    package var lastApplication = LastApplication.never
}

/// The store version a query's shown output was read at.
nonisolated package enum ShownVersion: Sendable, Equatable {
    /// No output was applied yet.
    case nothing
    /// The shown output was read at this version.
    case read(StoreVersion)
}

/// When a query last applied a result.
nonisolated package enum LastApplication: Sendable, Equatable {
    /// Never.
    case never
    /// At this frame.
    case frame(FrameTick)
}

/// Whether an owner is connected.
private enum Delivery<Output: Sendable> {
    /// `start` has not been called; no frame has been asked for.
    case unconnected
    /// Applications go to this closure.
    case connected((QueryApplication<Output>) -> Void)
}

/// Whether the shown output may be out of date.
private enum ReadDemand {
    /// Nothing happened since the last read started.
    case satisfied
    /// A commit, a parameter change or a refresh asks for a read.
    case needed
}

/// The job of the current generation.
private enum JobSlot {
    /// None runs.
    case idle
    /// This one runs.
    case running(JobTicket)
}

/// A result waiting for its frame.
private enum ReadySlot<Output: Sendable> {
    /// Nothing waits.
    case empty
    /// This result waits.
    case result(QueryResult<Output>)
}

/// What was applied last.
private enum AppliedMark {
    /// Nothing yet.
    case nothing
    /// An output of this generation read at this version.
    case version(UInt64, StoreVersion)
}

/// Whether a frame is asked for.
private enum FrameRequest {
    /// No frame is pending.
    case idle
    /// A frame was asked for and has not run.
    case pending
}

/// Names one job: its generation and its number.
nonisolated private struct JobTicket: Sendable, Equatable {
    /// The parameter generation it read for.
    let generation: UInt64
    /// Its number among all jobs of the query.
    let number: UInt64
}

/// A finished job.
nonisolated private struct QueryResult<Output: Sendable>: Sendable {
    /// Which job.
    let ticket: JobTicket
    /// What it produced.
    let outcome: QueryOutcome<Output>
}

/// What one job produced.
nonisolated private enum QueryOutcome<Output: Sendable>: Sendable {
    /// An output read at a version.
    case built(Versioned<Output>)
    /// The read failed.
    case failed(StoreFailure)
}
