import FabricCore
import FabricStore
import FabricTestTime
import FabricWork
import Foundation

/// Builds engines and importers for one owner, on the clocks the test passes: a test builds one `ManualTimeSource` and
/// moves time only through it, so every engine here can be driven to quiescence (`IntentEngine.runUntilQuiescent()`).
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
    init(owner: Owner, server: FakeServer, conditions: TestConditions = TestConditions(), time: TimeSource) throws {
        self.init(owner: owner, kinds: try TestRegistry.kinds(server: server), conditions: conditions, time: time)
    }

    /// A harness over `owner` with explicit kinds.
    init(owner: Owner, kinds: IntentKindRegistry, conditions: TestConditions, time: TimeSource) {
        self.owner = owner
        self.kinds = kinds
        self.conditions = conditions
        self.time = time
    }

    /// An engine over the owner that has not started, with `limits` on its remote steps, counting its scheduling
    /// snapshots in `census`.
    func engine(limits: RemoteStepLimits = .standard, census: ResourceCensus = .standalone()) -> IntentEngine {
        IntentEngine(
            writer: owner.writer, readers: owner.readers, feed: owner.feed, kinds: kinds, conditions: conditions,
            time: time, jitter: .none, limits: limits, census: census)
    }

    /// Inserts an intent in its own transaction.
    func insert<Kind: IntentKind>(_ new: NewIntent<Kind>) async throws -> IntentInsertion {
        let creator = IntentCreator(kinds: kinds)
        return try await owner.write { txn throws(StoreFailure) in try creator.insert(new, in: &txn) }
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
