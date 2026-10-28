import FabricCore
import FabricStore
import FabricTestTime
import FabricWork
import Foundation

/// One owner process with an engine running in a task, as the tests drive it.
final class RunningEngine: Sendable {
    /// The engine.
    let engine: IntentEngine
    /// The task running it.
    private let task: Task<Void, any Error>

    /// Starts `engine.run()`.
    init(_ engine: IntentEngine) {
        self.engine = engine
        task = Task { try await engine.run() }
    }

    /// Cancels the run without waiting for it to end.
    func cancel() {
        task.cancel()
    }

    /// Cancels the run and waits for it to end.
    func stop() async {
        task.cancel()
        _ = await task.result
    }
}

/// Builds engines and importers for one owner.
struct EngineHarness {
    /// The owner process.
    let owner: Owner
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The conditions.
    let conditions: TestConditions
    /// The clocks.
    let time: TimeSource

    /// A harness over `owner` with the test kinds on `server`.
    init(owner: Owner, server: FakeServer, conditions: TestConditions = TestConditions(), time: TimeSource = .system)
        throws
    {
        self.init(owner: owner, kinds: try TestRegistry.kinds(server: server), conditions: conditions, time: time)
    }

    /// A harness over `owner` with explicit kinds.
    init(owner: Owner, kinds: IntentKindRegistry, conditions: TestConditions, time: TimeSource) {
        self.owner = owner
        self.kinds = kinds
        self.conditions = conditions
        self.time = time
    }

    /// An engine over the owner that has not started, with `limits` on its remote steps.
    func engine(limits: RemoteStepLimits = .standard) -> IntentEngine {
        IntentEngine(
            writer: owner.writer, readers: owner.readers, feed: owner.feed, kinds: kinds, conditions: conditions,
            time: time, jitter: .none, limits: limits)
    }

    /// Starts an engine over the owner.
    func startEngine() -> RunningEngine {
        RunningEngine(
            IntentEngine(
                writer: owner.writer, readers: owner.readers, feed: owner.feed, kinds: kinds, conditions: conditions,
                time: time, jitter: .none))
    }

    /// Inserts an intent in its own transaction.
    func insert<Kind: IntentKind>(_ new: NewIntent<Kind>) async throws -> IntentInsertion {
        let creator = IntentCreator(kinds: kinds)
        return try await owner.write { txn throws(StoreFailure) in try creator.insert(new, in: &txn) }
    }
}

/// A manual clock as the engine's time source.
extension TimeSource {
    /// Both clocks are `clock`, counting `clock`'s activity.
    static func manual(_ clock: ManualClock) -> TimeSource {
        TimeSource(continuous: clock, suspending: clock, activity: clock.activity)
    }
}

/// A new internal intent of `Kind`.
func newIntent<Kind: IntentKind>(
    _ kind: Kind.Type, _ payload: Kind.Payload, key: String = UUID().uuidString, dependencies: [IntentDependency] = []
) -> NewIntent<Kind> {
    NewIntent<Kind>(
        id: IntentID.random(), payload: payload, key: IdempotencyKey(kind: Kind.id, naturalText: key),
        source: .internalWork, dependencies: dependencies, trace: TraceID.random())
}

/// Polls `condition` until it holds, failing after `timeout`.
func eventually(
    _ description: String, timeout: Duration = .seconds(20), _ condition: @Sendable () async throws -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while try await !condition() {
        guard ContinuousClock.now < deadline else {
            throw WaitTimedOut(description: description)
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// A condition that never held.
struct WaitTimedOut: Error {
    /// What was awaited.
    let description: String
}
