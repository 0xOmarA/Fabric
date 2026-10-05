internal import FabricCore
internal import FabricStore
internal import FabricTestDoubles
internal import Foundation
internal import Synchronization

/// The DC scenarios of the unread counts (DC 17, attack R1-P5).
package enum UnreadScenarios {
    /// Every scenario.
    package static func all() throws(BenchCatalogError) -> [any BenchScenario] {
        [try UnreadApplyFortyRooms()]
    }
}

/// `UnreadCounts` apply for one batch over 40 rooms with more than 1,000 unread events each, one new event and
/// five foreign receipt marks per room (DC 17: under 2 ms per batch; receipts cost nothing, 11.4).
///
/// `prepare` seeds the rooms through the real writer and merge (1,100 messages per room, so every main scope
/// is over the cap) and places one more message per room. Each run then replays the batch's projection pass
/// exactly as the batch applier runs it (DC 4.1): one transaction that, room by room inside the room's
/// savepoint, marks the room's newest event as placed by this transaction and the room's foreign receipts as
/// changed, and runs the per-event and per-room projections; the transaction is rolled back, so every run
/// sees the same store. The measured time is the projection pass plus one point update per room and the
/// transaction's begin and rollback; the merge itself is not in it, because the budget is the counts'.
package struct UnreadApplyFortyRooms: BenchScenario {
    /// `unread.apply40Rooms`.
    package let name: ScenarioName
    /// Gating, median within 2 ms.
    package let gate: ScenarioGate
    /// Enough runs for a stable median.
    package let plan: MeasurementPlan
    /// Where the store goes.
    private let workspace: BenchWorkspace
    /// The store, its writer and the staged events, built by `prepare`.
    private let state = PreparedUnread()

    /// Rooms in the batch.
    static let roomCount = 40
    /// Messages seeded per room before the staged one.
    static let seededPerRoom = 1_100
    /// Messages per seeding transaction.
    static let chunk = 275

    /// The scenario with its budget.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("unread.apply40Rooms")
        gate = .gating(budget: try Budget.declared(.median, limit: .milliseconds(2)))
        /* Fixed positive counts are always valid; the standard plan is only the type's required fallback. */
        plan = (try? MeasurementPlan(warmups: 5, measuredRuns: 60)) ?? .standard
        workspace = BenchWorkspace()
    }

    /// Seeds the store.
    package func prepare() async throws(BenchFailure) {
        try workspace.create()
        let folder = try workspace.freshFolder()
        do {
            state.set(try await UnreadBenchStore.seed(in: folder))
        } catch {
            throw .preparation(.seeding(error))
        }
    }

    /// Replays the batch's projection pass and rolls it back.
    package func iterate() async throws(BenchFailure) {
        guard let store = state.get() else {
            throw .iteration(.unexpectedCount(expected: 1, actual: 0))
        }
        do {
            try await store.replayBatch()
        } catch {
            throw .iteration(.seeding(.store(error)))
        }
    }

    /// Releases the writer and removes the store.
    package func teardown() async {
        await state.get()?.writer.release()
        workspace.remove()
    }
}

/// The prepared store of the scenario, set once by `prepare`.
private final class PreparedUnread: Sendable {
    /// The store.
    private let store = Mutex<UnreadBenchStore?>(nil)

    /// An empty holder.
    init() {}

    /// Sets the store.
    func set(_ value: UnreadBenchStore) {
        store.withLock { $0 = value }
    }

    /// The store, when prepared.
    func get() -> UnreadBenchStore? {
        store.withLock { $0 }
    }
}
