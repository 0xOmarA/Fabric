import FabricCore
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestStore
import FabricTestTime

/// Syncing until a state the owner's own commits bring, without a clock.
extension EngineOwner {
    /// Runs one engine on a fresh stop until a snapshot satisfies `condition`, then stops it as a terminating process
    /// would and returns the stop's reason.
    ///
    /// The wait wakes only on the owner's commits (its `ChangeFeed`): the store is read once at the start and again
    /// after each commit the engine's writer publishes, never on a timer and never against a deadline, so a loaded
    /// machine slows the test down instead of failing it and nothing is polled. The engine stopping before the state
    /// is reached ends the wait with its reason. No time limit bounds the wait (docs/TESTING.md: a hang is the
    /// runner's to report), so a test waits here only for what sync delivers, never for the read under test.
    @discardableResult
    func syncUntilCommitted(
        observer: any SyncObserver = SilentSyncObserver(), time: TimeSource? = nil,
        until condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool
    ) async throws -> SyncStopReason {
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: parts(observer: observer, time: time), stop: stop)
        let commits = feed.subscribeToEveryCommit()
        let run = Task { () async throws -> SyncStopReason in try await engine.run() }
        let readers = self.readers
        let end = try await withThrowingTaskGroup(of: CommittedWaitEnd.self, returning: CommittedWaitEnd?.self) { group in
            group.addTask {
                try await Self.held(condition, on: commits, readers: readers)
                return .held
            }
            group.addTask {
                .engineStopped(String(describing: await run.result))
            }
            do {
                let first = try await group.next()
                stop.request(.terminating)
                group.cancelAll()
                return first
            } catch {
                stop.request(.terminating)
                group.cancelAll()
                throw error
            }
        }
        switch end {
        case .held:
            return try await run.value
        case .engineStopped(let reason):
            throw HarnessFailure.malformed(what: "the store reaching the awaited state", reason: "the engine stopped first: \(reason)")
        case nil:
            throw HarnessFailure.malformed(what: "the store reaching the awaited state", reason: "the wait ended without an outcome")
        }
    }

    /// Returns once a snapshot read now or after one of `commits` satisfies `condition`; throws `CancellationError`
    /// when the wait is cancelled first.
    private static func held(
        _ condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool, on commits: ChangeSubscription, readers: ReaderPool
    ) async throws {
        if try await readers.read(condition).value {
            return
        }
        for await _ in commits.wakeups {
            _ = commits.drain()
            if try await readers.read(condition).value {
                return
            }
        }
        throw CancellationError()
    }
}

/// Running an engine as tracked work of the fixture's clocks, and waiting for its commits with a wait that fails at idle.
extension EngineOwner {
    /// Starts an engine over `parts`, stopped through `stop`, as a tracked task of the fixture's clocks
    /// (`sync.engine`), so its apply counts busy in their activity: `advance` returns only once what a step woke in
    /// the engine has parked again, and `untilCommitted` can tell an engine that went idle from one still applying.
    /// The task's value is the engine's end.
    func startTracked(_ parts: SyncEngineParts, stop: SyncStopSwitch) -> Task<Result<SyncStopReason, SyncEngineFailure>, Never> {
        let engine = SyncEngine(parts: parts, stop: stop)
        return fixture.net.clocks.activity.root("sync.engine") { () async -> Result<SyncStopReason, SyncEngineFailure> in
            do throws(SyncEngineFailure) {
                return .success(try await engine.run())
            } catch {
                return .failure(error)
            }
        }
    }

    /// The first non-nil value of `read` over a snapshot, read now and after each commit of the owner's writer.
    ///
    /// It fails at once with `EngineCommitWaitFailure.idle` when the fixture's tracked work (an engine started with
    /// `startTracked`, the coordinator) is idle, no task busy and none waiting on the outside (a request on the wire),
    /// and one more read still finds nothing: nothing can commit then without a new stimulus, so a commit that never
    /// comes fails the test instead of hanging it. A wait that ends neither way (the engine waits on the wire for
    /// good) is registered with `PendingWaits` under `what`, so the runner's hang report names it.
    func untilCommitted<Value: Sendable>(
        _ what: String, _ read: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value?
    ) async throws -> Value {
        let readers = self.readers
        let clocks = fixture.net.clocks
        do {
            return try await PendingWaits.shared.awaiting(what) { () async throws(CommitWaitFailure<StoreFailure>) -> Value in
                try await CommitWait.until(feed: feed, idle: clocks.activity) { () async throws(StoreFailure) -> Value? in
                    try await readers.read(read).value
                }
            }
        } catch .idle {
            throw EngineCommitWaitFailure.idle(what, clocks: clocks.report.description)
        } catch .read(let failure) {
            throw failure
        } catch {
            throw EngineCommitWaitFailure.stoppedWaiting(what)
        }
    }
}

/// Why `EngineOwner.untilCommitted` found nothing.
enum EngineCommitWaitFailure: Error {
    /// The fixture's work went idle before a commit brought what the wait read for; `clocks` is what the fixture's
    /// clocks held then.
    case idle(String, clocks: String)
    /// The wait ended (its task cancelled or the feed closed) before it found what it read for.
    case stoppedWaiting(String)
}

/// How a commit-driven wait ended.
private enum CommittedWaitEnd: Sendable {
    /// The awaited state was committed.
    case held
    /// The engine stopped first; the description of its result.
    case engineStopped(String)
}
