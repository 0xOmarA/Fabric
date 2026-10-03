package import FabricCore
package import FabricTestDoubles

/// The scenarios that exercise the framework itself, so `scripts/bench.sh` has something real to gate on
/// before any owner has registered a scenario, and so the test doubles' costs are visible.
package enum FrameworkScenarios {
    /// Both framework scenarios.
    package static func all() throws(BenchCatalogError) -> [any BenchScenario] {
        [try SyncBodyGeneration(), try TimelineSeeding()]
    }
}

/// Builds a 50-room, four-event-per-room synthetic `/sync` body, the shape of BB 9.1's segment budget input.
package struct SyncBodyGeneration: BenchScenario {
    /// `framework.syncBodyGeneration`.
    package let name: ScenarioName
    /// The body each run builds.
    private let spec: SyntheticSyncSpec

    /// The scenario with its fixed spec.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("framework.syncBodyGeneration")
        do {
            spec = try SyntheticSyncSpec(seed: 1, roomCount: 50, eventsPerRoom: 4)
        } catch {
            throw .invalidSyncSpecification(error)
        }
    }

    /// Builds the body and refuses an empty one.
    package func iterate() async throws(BenchFailure) {
        guard !SyntheticSyncBody(spec).bytes.isEmpty else {
            throw .iteration("the synthetic sync body is empty")
        }
    }
}

/// Seeds a fresh account store with 100 rooms of 10 messages through the real fenced writer.
package struct TimelineSeeding: BenchScenario {
    /// `framework.timelineSeeding`.
    package let name: ScenarioName
    /// Where this scenario's stores go.
    private let workspace: BenchWorkspace
    /// The content each run seeds.
    private let timeline: SyntheticTimeline
    /// The account every seeded store belongs to.
    private let account: AccountKey

    /// The scenario with its fixed timeline.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("framework.timelineSeeding")
        workspace = BenchWorkspace()
        do {
            timeline = SyntheticTimeline(try SyntheticTimelineSpec(seed: 1, roomCount: 100, eventsPerRoom: 10))
        } catch {
            throw .invalidTimeline(error)
        }
        do {
            account = try AccountKey("00000000000000000000000000000001")
        } catch {
            throw .invalidAccount(error)
        }
    }

    /// Creates the folder the stores go in.
    package func prepare() async throws(BenchFailure) {
        try workspace.create()
    }

    /// Seeds a new store and checks it holds every room.
    package func iterate() async throws(BenchFailure) {
        let report = try await seedOnce()
        guard report.rooms == timeline.spec.roomCount else {
            throw .iteration("seeded \(report.rooms) of \(timeline.spec.roomCount) rooms")
        }
    }

    /// Removes every store the runs created.
    package func teardown() async {
        workspace.remove()
    }

    /// Creates and seeds one store in a folder of its own.
    private func seedOnce() async throws(BenchFailure) -> SeedingReport {
        let folder = workspace.freshFolder()
        do {
            return try await SyntheticTimelineSeeder(timeline).seedFreshRoot(at: folder, account: account).report
        } catch {
            throw .iteration("seeding failed: \(error)")
        }
    }
}
