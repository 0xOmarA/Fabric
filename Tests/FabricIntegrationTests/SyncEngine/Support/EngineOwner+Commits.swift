import FabricCore
import FabricStore
import FabricSync
import FabricTestHarness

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

/// How a commit-driven wait ended.
private enum CommittedWaitEnd: Sendable {
    /// The awaited state was committed.
    case held
    /// The engine stopped first; the description of its result.
    case engineStopped(String)
}
