import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Property tests of `TimelineMerge.apply` over random interleavings (DC 20.4).
///
/// Weaker oracle: the reference model is a list-of-lists simulator written by Fabric's authors (DC 20.2); each
/// step is also checked against ground-truth invariants derived only from the scripted server's event order
/// (no event twice, server order, no hidden hole, usable gap tokens), and every scenario ends by filling main
/// to the room's start and comparing it with the server's history. The integration oracle (tuwunel's full
/// `/messages` history) complements both.
///
/// The gating tests run checked-in seed corpora, chosen from the full sweeps so that together they reach every
/// `MergeFeature`; each test asserts the features its corpus reached, so a change that makes the corpus miss a path
/// of the merge fails here instead of silently testing less. The full sweeps are `MergeSweepTool`, which only runs on
/// request and names the seeds to add: any failing seed, and a greedy corpus that covers what the sweep reached.
@Suite(.scratchDirectory)
struct MergePropertyTests {
    /// The mixed corpus: scenarios of 50 operations (syncs with faulted `limited` flags, overlapping pages in both
    /// directions, `/context` islands, permalinks racing a sync), the greedy cover of the 2,000-scenario sweep.
    static let mixedCorpus: [UInt64] = [
        0xC45_0030, 0xC45_003E, 0xC45_0073, 0xC45_007C, 0xC45_012E, 0xC45_0154, 0xC45_0159, 0xC45_0163, 0xC45_0170, 0xC45_018A, 0xC45_0378, 0xC45_0509, 0xC45_0591,
    ]
    /// The island-heavy corpus: scenarios of 30 operations, the greedy cover of the 1,000-scenario sweep.
    static let islandCorpus: [UInt64] = [
        0x1A_004A, 0x1A_0060, 0x1A_010F, 0x1A_0114, 0x1A_0168, 0x1A_01FA, 0x1A_0272, 0x1A_028C, 0x1A_0295, 0x1A_0370, 0x1A_03A3,
    ]
    /// Every feature either full sweep reaches (both reach the same 90), as `step.signal`, sorted.
    static let sweepFeatures: [String] = [
        "backwardPage.boundaryPlaced", "backwardPage.foldedFromIsland", "backwardPage.gapClosed", "backwardPage.gapFoldedFromIsland",
        "backwardPage.gapsCoalesced", "backwardPage.insertedInMain", "backwardPage.placedInIsland", "backwardPage.placedNothing",
        "context.boundaryPlaced", "context.foldedFromIsland", "context.gapClosed", "context.gapCreated", "context.gapFoldedFromIsland",
        "context.gapsCoalesced", "context.insertedInMain", "context.placedInIsland", "context.placedNothing", "firstFillPage.boundaryPlaced",
        "firstFillPage.foldedFromIsland", "firstFillPage.gapClosed", "firstFillPage.gapFoldedFromIsland", "firstFillPage.gapsCoalesced",
        "firstFillPage.insertedInMain", "firstFillPage.placedNothing", "forwardPage.foldedFromIsland", "forwardPage.gapClosed",
        "forwardPage.gapFoldedFromIsland", "forwardPage.gapsCoalesced", "forwardPage.insertedInMain", "forwardPage.placedInIsland",
        "forwardPage.placedNothing", "laterFillPage.boundaryPlaced", "laterFillPage.foldedFromIsland", "laterFillPage.gapClosed",
        "laterFillPage.gapFoldedFromIsland", "laterFillPage.gapsCoalesced", "laterFillPage.insertedInMain", "laterFillPage.placedNothing",
        "overlappingBackwardPage.boundaryPlaced", "overlappingBackwardPage.foldedFromIsland", "overlappingBackwardPage.gapClosed",
        "overlappingBackwardPage.gapFoldedFromIsland", "overlappingBackwardPage.gapsCoalesced", "overlappingBackwardPage.insertedInMain",
        "overlappingBackwardPage.placedInIsland", "overlappingBackwardPage.placedNothing", "racingContext.boundaryPlaced",
        "racingContext.foldedFromIsland", "racingContext.gapClosed", "racingContext.gapCreated", "racingContext.gapFoldedFromIsland",
        "racingContext.gapsCoalesced", "racingContext.insertedInMain", "racingContext.placedInIsland", "racingContext.placedNothing",
        "racingSync.boundaryPlaced", "racingSync.foldedFromIsland", "racingSync.gapClosed", "racingSync.gapCreated", "racingSync.gapFoldedFromIsland",
        "racingSync.gapsCoalesced", "racingSync.insertedInMain", "racingSync.liveEndBroken", "racingSync.liveEndContinued",
        "syncRewrittenFalse.boundaryPlaced", "syncRewrittenFalse.foldedFromIsland", "syncRewrittenFalse.gapClosed", "syncRewrittenFalse.gapCreated",
        "syncRewrittenFalse.gapFoldedFromIsland", "syncRewrittenFalse.insertedInMain", "syncRewrittenFalse.liveEndBroken",
        "syncRewrittenFalse.liveEndContinued", "syncStripped.boundaryPlaced", "syncStripped.foldedFromIsland", "syncStripped.gapClosed",
        "syncStripped.gapCreated", "syncStripped.gapFoldedFromIsland", "syncStripped.gapsCoalesced", "syncStripped.insertedInMain",
        "syncStripped.liveEndBroken", "syncStripped.liveEndContinued", "syncUnfaulted.boundaryPlaced", "syncUnfaulted.foldedFromIsland",
        "syncUnfaulted.gapClosed", "syncUnfaulted.gapCreated", "syncUnfaulted.gapFoldedFromIsland", "syncUnfaulted.gapsCoalesced",
        "syncUnfaulted.insertedInMain", "syncUnfaulted.liveEndBroken", "syncUnfaulted.liveEndContinued",
    ]

    /// Every scenario of the mixed corpus leaves the store equal to the reference model after every operation, never
    /// contradicts the server's order, and fills to the exact history (C45); together they reach every merge
    /// feature.
    @Test func mergeMatchesReferenceModel() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        let scenarios = Self.mixedCorpus.map { MergeScenario(mix: .mixed, seed: $0, operations: 50) }

        // Act
        let runs = try await fixture.write { txn throws(StoreFailure) in try scenarios.map { scenario throws(StoreFailure) in try scenario.run(&txn) } }
        let failures = zip(scenarios, runs).flatMap { scenario, run in run.failures.map { "seed \(scenario.seed): \($0)" } }
        let reached = runs.reduce(into: Set<MergeFeature>()) { $0.formUnion($1.features) }

        // Assert
        #expect(failures.isEmpty, "\(failures.prefix(3).joined(separator: "\n\n"))")
        #expect(reached.map(\.description).sorted() == Self.sweepFeatures)
    }

    /// At `MergeSite.liveEnd` every island holding a known event of the batch is spliced into main after its
    /// last item: over the island-heavy corpus (islands from permalinks, sync responses overlapping them or built
    /// before the permalink was opened) no batch event stays in an island after a sync, no gapless hole appears
    /// between main's previous end and the spliced events, and the store matches the model (R2-INTEGRITY-01); the
    /// corpus splices islands at the live end and by pages, and races permalinks.
    @Test func syncBatchEventsAlwaysLandInMain() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        let scenarios = Self.islandCorpus.map { MergeScenario(mix: .islandHeavy, seed: $0, operations: 30) }

        // Act
        let runs = try await fixture.write { txn throws(StoreFailure) in try scenarios.map { scenario throws(StoreFailure) in try scenario.run(&txn) } }
        let failures = zip(scenarios, runs).flatMap { scenario, run in run.failures.map { "seed \(scenario.seed): \($0)" } }
        let reached = runs.reduce(into: Set<MergeFeature>()) { $0.formUnion($1.features) }

        // Assert
        #expect(failures.isEmpty, "\(failures.prefix(3).joined(separator: "\n\n"))")
        #expect(reached.map(\.description).sorted() == Self.sweepFeatures)
    }
}

/// The full random sweeps behind the corpora of `MergePropertyTests`, as a tool: it runs only when
/// `FABRIC_MERGE_SWEEP=1` (`scripts/test.sh unit -- --filter MergeSweepTool` with the variable set), never in a gating
/// run. It fails on any failing seed, naming it, which then joins its corpus as a regression seed; and it prints, for
/// each mix, a smallest-first greedy set of seeds that reaches every feature the sweep reached, which is how the corpora
/// were chosen.
@Suite(.scratchDirectory)
struct MergeSweepTool {
    /// The environment value that runs the sweeps.
    static let variable = "FABRIC_MERGE_SWEEP"

    /// 2,000 mixed scenarios of 50 operations from seed `0xC45_0000` and 1,000 island-heavy scenarios of 30 from
    /// `0x1A_0000`: no seed fails, and the corpus of each mix is printed.
    @Test(.enabled(if: ProcessInfo.processInfo.environment[MergeSweepTool.variable] == "1"))
    func mergeSweepNamesFailingSeedsAndPrintsACoveringCorpus() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        let sweeps = [
            (0..<2_000).map { MergeScenario(mix: .mixed, seed: 0xC45_0000 + UInt64($0), operations: 50) },
            (0..<1_000).map { MergeScenario(mix: .islandHeavy, seed: 0x1A_0000 + UInt64($0), operations: 30) },
        ]

        // Act
        var failures: [String] = []
        for sweep in sweeps {
            var reachedBySeed: [UInt64: Set<MergeFeature>] = [:]
            for chunk in stride(from: 0, to: sweep.count, by: 100) {
                let batch = Array(sweep[chunk..<min(chunk + 100, sweep.count)])
                let runs = try await fixture.write { txn throws(StoreFailure) in try batch.map { scenario throws(StoreFailure) in try scenario.run(&txn) } }
                for (scenario, run) in zip(batch, runs) {
                    failures += run.failures.map { "seed \(scenario.seed): \($0)" }
                    reachedBySeed[scenario.seed] = run.features
                }
            }
            let reached = reachedBySeed.values.reduce(into: Set<MergeFeature>()) { $0.formUnion($1) }
            print("merge sweep \(sweep.first?.mix ?? .mixed): reached \(reached.sorted().map(\.description))")
            print("merge sweep \(sweep.first?.mix ?? .mixed): corpus \(Self.greedyCover(reachedBySeed).map { "0x" + String($0, radix: 16, uppercase: true) })")
        }

        // Assert
        #expect(failures.isEmpty, "\(failures.prefix(3).joined(separator: "\n\n"))")
    }

    /// Seeds chosen greedily, each adding the most features not yet reached (ties to the smaller seed), until they
    /// reach every feature any seed reached.
    static func greedyCover(_ reachedBySeed: [UInt64: Set<MergeFeature>]) -> [UInt64] {
        let all = reachedBySeed.values.reduce(into: Set<MergeFeature>()) { $0.formUnion($1) }
        var covered: Set<MergeFeature> = []
        var chosen: [UInt64] = []
        while covered != all {
            let best = reachedBySeed.keys.sorted().max { lhs, rhs in
                (reachedBySeed[lhs] ?? []).subtracting(covered).count < (reachedBySeed[rhs] ?? []).subtracting(covered).count
            }
            guard let best else {
                break
            }
            chosen.append(best)
            covered.formUnion(reachedBySeed[best] ?? [])
        }
        return chosen.sorted()
    }
}
