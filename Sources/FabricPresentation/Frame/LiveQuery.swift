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
    private var delivery: ((QueryApplication<Definition.Output>) -> Void)?
    /// The parameters of the current generation.
    package private(set) var parameters: Definition.Parameters
    /// The current generation, raised by every parameter change.
    private var generation: UInt64 = 0
    /// Changes that arrive during a read request one follow-up, after publication.
    private var needsRead = true
    /// A covered tab needs one local result and at most one pending invalidation.
    private var preparing = false
    private var listenerStarted = false
    private var readOnWake = false
    /// A generation can be reading or waiting to publish, never both.
    private enum Phase {
        case idle
        case reading(ModelTask)
        case ready(QueryApplication<Definition.Output>)
    }

    private var phase = Phase.idle
    private var framePending = false
    private var applied: (generation: UInt64, version: StoreVersion)?
    package var shownVersion: StoreVersion? { applied?.version }

    /// Only incremental queries need a prior page. Borrow the model's current output at read time.
    package var previousOutput: (() -> Definition.Output?)?
    /// Counts for tests and diagnostics.
    package private(set) var statistics = LiveQueryStatistics()
    /// Optional cache preparation on the read job. It cannot publish the result. Delivery
    /// still checks the generation and version and waits for a frame.
    var prepareForDisplay: (@MainActor (Definition.Output) async -> Void)?

    /// A query over `feed` that reads through `reader` and asks `scheduler` for frames. It subscribes at once, so
    /// no commit between construction and `start` is missed.
    package init(
        definition: Definition, parameters: Definition.Parameters, reader: any SnapshotReading, feed: ChangeFeed,
        scheduler: any FrameScheduling
    ) {
        tasks = ModelTasks(taskActivity: feed.taskActivity)
        self.definition = definition
        self.parameters = parameters
        self.reader = reader
        self.feed = feed
        self.scheduler = scheduler
        subscription = feed.subscribe(definition.interest)
    }

    /// Reads a candidate while leaving the active query and its parameters alone.
    package func prepare(_ parameters: Definition.Parameters) async -> (Versioned<Definition.Output>, CommitLatch)? {
        let definition = definition
        let dirty = feed.latch { definition.touches($0.changes, parameters: parameters) }
        let result = await Self.execute(definition: definition, parameters: parameters, prior: nil, reader: reader)
        guard case .output(let value, let version)? = result, !dirty.isSet, !Task.isCancelled else { return nil }
        return (Versioned(value: value, version: version), dirty)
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
        guard delivery == nil else { return }
        delivery = deliver
        self.readOnWake = readOnWake
        if preparing { holdUpdates() } else { listen() }
        if readImmediately {
            startJob(prior: previousOutput?(), verifying: opening)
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
                } else if self.readOnWake, !self.framePending, case .idle = self.phase {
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
        guard case .idle = phase else { return false }
        return !needsRead && applied?.generation == generation
    }

    /// A commit can already be queued before the listener requests its read.
    var hasCurrentOutput: Bool { settled && !subscription.hasPendingRecords }

    /// Watch the same inputs after the view lets its query go. Subscribe before
    /// checking the mailbox so a racing commit cannot leave a reusable stale page.
    func watchCurrentOutput() -> CommitLatch? {
        let changed = feed.latch { [definition, parameters] in definition.touches($0.changes, parameters: parameters) }
        return hasCurrentOutput ? changed : nil
    }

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
        guard refreshPrepared() else { return false }
        // Opening a prepared view is itself a presentation boundary. Use a
        // completed, still-current read before laying out its first frame.
        publishIfReady()
        return true
    }

    /// Coalesce a burst of history writes into one read. A commit may already be in
    /// the mailbox even if the listener has not run. Return false when the owner
    /// must drop its old content. A clean read in progress can finish normally.
    package func refreshPrepared() -> Bool {
        collectChanges()
        guard needsRead else { return true }
        supersede()
        startJob(prior: nil)
        return false
    }

    /// Finish an already-started local read while its owner is preparing a
    /// destination. The subscription stays covered and never waits for a new commit.
    package func finishPreparation() async {
        guard preparing, case .reading = phase else { return }
        await tasks.untilRunning(atMost: listenerStarted ? 1 : 0)
    }

    /// Switches to a new generation. A user-initiated switch can start its read before the next display refresh.
    /// Results from older generations are discarded when they arrive.
    package func update(_ parameters: Definition.Parameters, readImmediately: Bool = false) {
        guard parameters != self.parameters else {
            return
        }
        self.parameters = parameters
        if preparing { holdUpdates() }
        supersede()
        if readImmediately {
            startJob(prior: previousOutput?())
        } else {
            requestFrame()
        }
    }

    /// End the old generation before cancelling its read. A result already waiting for a
    /// frame is stale too. Never let a late completion clear the new generation's work.
    private func supersede() {
        generation &+= 1
        needsRead = true
        switch phase {
        case .reading(let task): task.cancel()
        case .ready: statistics.discardedResults += 1
        case .idle: break
        }
        phase = .idle
    }

    /// Reads again at the next frame though no commit asked for it (after a failure, on activation).
    package func refresh() {
        needsRead = true
        requestFrame()
    }

    /// Reads again in a new generation with the same parameters: a read that started before this call is discarded
    /// when it ends, so the next application reflects every commit made before the call (an owner that must know what
    /// a commit it was told of brought, not what an earlier read still in flight saw).
    package func rereadFromNow() {
        supersede()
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

    /// Publish before draining, so a burst cannot overwrite a page before it is displayed.
    package func frame(_ tick: FrameTick) {
        framePending = false
        publishIfReady()
        readChanges()
    }

    private func publishIfReady() {
        if case .ready(let result) = phase {
            phase = .idle
            apply(result)
        }
    }

    private func readChanges() {
        collectChanges()
        guard needsRead, case .idle = phase, !preparing || statistics.readsStarted == 0 else { return }
        startJob(prior: previousOutput?())
    }

    /// A held subscription hands back at most one matching record.
    private func collectChanges() {
        let records = subscription.drain()
        statistics.recordsDrained += records.count
        if records.contains(where: { definition.touches($0.changes, parameters: parameters) }) {
            needsRead = true
        }
    }

    private func apply(_ result: QueryApplication<Definition.Output>) {
        let interval = Signposts.begin(.uiApply)
        defer { interval.end() }
        switch result {
        case .output(_, let version):
            if let applied, applied.generation == generation, applied.version > version {
                statistics.discardedResults += 1
                return
            }
            applied = (generation, version)
        case .failure(let failure):
            Log.ui.error("a view-model read failed: \(cases: failure)")
        }
        statistics.applications += 1
        delivery?(result)
    }

    /// One read and build at a time. Changing parameters supersedes the entire generation.
    private func startJob(prior: Definition.Output?, verifying opening: Versioned<Definition.Output>? = nil) {
        needsRead = false
        statistics.readsStarted += 1
        let current = generation
        phase = .reading(tasks.spawnCancellable { [weak self, definition, parameters, reader] in
            let result = await Self.execute(definition: definition, parameters: parameters, prior: prior, reader: reader, verifying: opening)
            if case .output(let output, _)? = result, self?.generation == current, !Task.isCancelled {
                await self?.prepareForDisplay?(output)
            }
            guard let self else { return }
            guard generation == current else {
                statistics.discardedResults += 1
                return
            }
            if let result {
                phase = .ready(result)
            } else {
                phase = .idle
                statistics.discardedResults += 1
            }
            requestFrame()
        })
    }

    private func requestFrame() {
        guard !framePending else { return }
        framePending = true
        scheduler.requestFrame(for: self)
    }

    /// One reader hop and the build, on the global concurrent executor, never on the main actor (backbone 6.2).
    @concurrent private nonisolated static func execute(
        definition: Definition, parameters: Definition.Parameters, prior: Definition.Output?, reader: any SnapshotReading,
        verifying opening: Versioned<Definition.Output>? = nil
    ) async -> QueryApplication<Definition.Output>? {
        guard !Task.isCancelled else { return nil }
        do throws(StoreFailure) {
            let page = try await reader.read { snapshot throws(StoreFailure) -> Definition.Page? in
                guard !Task.isCancelled, opening?.version != snapshot.version else { return nil }
                return try definition.read(parameters, prior: prior, in: snapshot)
            }
            guard !Task.isCancelled else { return nil }
            if let opening, opening.version == page.version { return .output(opening.value, version: opening.version) }
            guard let value = page.value else { return nil }
            let output = definition.build(value, parameters: parameters, prior: prior)
            return .output(output, version: page.version)
        } catch {
            return .failure(error)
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

/// The last usable page stays on screen after a failed refresh. A first failure
/// has no page and must be shown as an error instead of an empty list.
package enum QueryContent<Value> {
    case loading
    case loaded(Value)
    case failedKeeping(Value, StoreFailure)
    case failed(StoreFailure)

    package var displayed: Value? {
        switch self {
        case .loaded(let value), .failedKeeping(let value, _): value
        case .loading, .failed: nil
        }
    }

    package func applying(_ result: QueryApplication<Value>) -> Self where Value: Sendable {
        applying(result) { output, _ in output }
    }

    func applying<Output>(_ result: QueryApplication<Output>, load: (Output, StoreVersion) -> Value) -> Self {
        switch result {
        case .output(let output, let version): .loaded(load(output, version))
        case .failure(let failure): displayed.map { .failedKeeping($0, failure) } ?? .failed(failure)
        }
    }
}

/// Counts of one live query, so tests check the per-frame rules with numbers (BB-A8, PERF-07, Law 19).
nonisolated package struct LiveQueryStatistics: Sendable, Equatable {
    /// Results applied (at most one per frame by construction).
    package var applications = 0
    /// Reader hops started.
    package var readsStarted = 0
    /// Results dropped because a newer generation or store version was already current.
    package var discardedResults = 0
    /// Commit records drained from the mailbox.
    package var recordsDrained = 0
}
