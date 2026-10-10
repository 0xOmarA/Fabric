internal import FabricCore
internal import FabricStore
internal import FabricSync
internal import FabricTestDoubles
internal import Foundation
internal import Synchronization

/// The DC scenario of the writer's fence check (backbone 3.2, 9.1 "Fence check: under 5 µs").
package enum FenceScenarios {
    /// Every scenario.
    package static func all() throws(BenchCatalogError) -> [any BenchScenario] {
        [try StoreFenceCheck()]
    }
}

/// The fence check, 1,000 times per run: the statement `FencedWriter` runs after `BEGIN IMMEDIATE` and before the body
/// of every write (`SELECT generation FROM ownership WHERE id = 1`, compared with the lease's generation), on a
/// connection of a real account store, prepared once as the writer's statement cache holds it. One run is one read
/// transaction executing the check 1,000 times, so the budget of 5 µs per check is a median of 5 ms per run.
///
/// Weaker oracle: the writer's own check is private to `FencedWriter` (a frozen API, BB 1.1), so the scenario runs the
/// same SQL through the same statement runner on a reader connection of the store rather than inside a write
/// transaction; the comparison with the lease's generation costs one integer compare, which the scenario performs too.
/// The run's one actor hop and transaction begin are amortised over the 1,000 checks.
package struct StoreFenceCheck: BenchScenario {
    /// `store.fence`.
    package let name: ScenarioName
    /// Gating, median within 5 ms per 1,000 checks.
    package let gate: ScenarioGate
    /// Enough runs for a stable median.
    package let plan: MeasurementPlan
    /// Where the store goes.
    private let workspace: BenchWorkspace
    /// The readers over the store, opened by `prepare`.
    private let state = PreparedFence()

    /// Fence checks per run.
    static let checksPerRun = 1_000

    /// The scenario with its budget.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("store.fence")
        gate = .gating(budget: try Budget.declared(.median, limit: .microseconds(5 * Self.checksPerRun)))
        /* Fixed positive counts are always valid; the standard plan is only the type's required fallback. */
        plan = (try? MeasurementPlan(warmups: 10, measuredRuns: 100)) ?? .standard
        workspace = BenchWorkspace()
    }

    /// Creates an account store and opens one reader on it.
    package func prepare() async throws(BenchFailure) {
        try workspace.create()
        let folder = try workspace.freshFolder()
        do {
            state.set(try FenceBenchStore.open(in: folder))
        } catch {
            throw .preparation(.seeding(error))
        }
    }

    /// Runs the check 1,000 times in one read transaction.
    package func iterate() async throws(BenchFailure) {
        guard let store = state.get() else {
            throw .iteration(.unexpectedCount(expected: 1, actual: 0))
        }
        let passed: Int
        do {
            passed = try await store.checkFence(times: Self.checksPerRun)
        } catch {
            throw .iteration(.seeding(.store(error)))
        }
        guard passed == Self.checksPerRun else {
            throw .iteration(.unexpectedCount(expected: Self.checksPerRun, actual: passed))
        }
    }

    /// Removes the store.
    package func teardown() async {
        workspace.remove()
    }
}

/// A new account store with one reader, the generation its `ownership` row starts with.
struct FenceBenchStore: Sendable {
    /// The reader.
    let readers: ReaderPool
    /// The generation a fence check compares with: the creation's 0.
    let generation: Int64

    /// Creates the store under `folder`.
    static func open(in folder: URL) throws(SyntheticSeedingError) -> FenceBenchStore {
        let secrets = EphemeralSecretStore()
        do throws(EphemeralSecretStoreError) {
            try secrets.provisionSealingKey(.sealingKey, seed: 11)
        } catch {
            throw .secrets(error)
        }
        let modules: SchemaModuleSet
        do throws(SchemaModuleSetError) {
            modules = try AccountSchema.dataCoreModuleSet()
        } catch {
            throw .modules(error)
        }
        do throws(StoreFailure) {
            let key = try BenchIDs.identifier { () throws(IdentifierError) in try AccountKey("00000000000000000000000000000050") }
            let location = StoreLocation(root: FabricPaths(root: folder), account: key)
            _ = try AccountStoreFile.create(location, modules: modules, creator: .app)
            let readers = try ReaderPool(
                store: location, connections: ReaderCount.forRole(.agent), profile: .agent, sealing: secrets.sealingKeyProvider(for: .sealingKey))
            return FenceBenchStore(readers: readers, generation: 0)
        } catch {
            throw .store(error)
        }
    }

    /// Runs the fence check `times` times on one snapshot; returns how many found the expected generation.
    func checkFence(times: Int) async throws(StoreFailure) -> Int {
        let generation = generation
        return try await readers.read { snapshot throws(StoreFailure) in
            var passed = 0
            for _ in 0..<times {
                if try snapshot.query(FenceProbe.generation, NoBindings()).first == generation {
                    passed += 1
                }
            }
            return passed
        }.value
    }
}

/// The fence check's statement (FabricStore's `CoreWriterQuery.generation`).
enum FenceProbe: StoreQuery {
    /// The stored generation.
    case generation

    /// No parameters.
    typealias Bindings = NoBindings
    /// One integer.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT generation FROM ownership WHERE id = 1" }
    /// The core module.
    var module: SchemaModuleID { .core }
}

/// The prepared store of the scenario, set once by `prepare`.
private final class PreparedFence: Sendable {
    /// The store.
    private let store = Mutex<FenceBenchStore?>(nil)

    /// An empty holder.
    init() {}

    /// Sets the store.
    func set(_ value: FenceBenchStore) {
        store.withLock { $0 = value }
    }

    /// The store, when prepared.
    func get() -> FenceBenchStore? {
        store.withLock { $0 }
    }
}
