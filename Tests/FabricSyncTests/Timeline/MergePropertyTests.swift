import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Property tests of `TimelineMerge.apply` over random interleavings (DC 20.4).
///
/// Weaker oracle: the reference model is a list-of-lists simulator written by Fabric's authors (DC 20.2); each
/// step is also checked against ground-truth invariants derived only from the scripted server's event order
/// (no event twice, server order, no hidden hole, usable gap tokens), and every scenario ends by filling main
/// to the room's start and comparing it with the server's history. The integration oracle (tuwunel's full
/// `/messages` history) complements both.
@Suite(.serialized, .scratchDirectory)
struct MergePropertyTests {
    /// 2,000 random scenarios of 50 operations, 10^5 operations in all (syncs with faulted `limited` flags,
    /// overlapping pages in both directions, `/context` islands, permalinks racing a sync), leave the store
    /// equal to the reference model after every operation, never contradict the server's order, and fill to
    /// the exact history (C45).
    @Test func mergeMatchesReferenceModel() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        let scenarios = (0..<2_000).map { MergeScenario(mix: .mixed, seed: 0xC45_0000 + UInt64($0), operations: 50) }

        // Act
        var failures: [String] = []
        for chunk in stride(from: 0, to: scenarios.count, by: 100) {
            let batch = Array(scenarios[chunk..<min(chunk + 100, scenarios.count)])
            failures += try await fixture.write { txn throws(StoreFailure) in
                var found: [String] = []
                for scenario in batch {
                    found += try scenario.run(&txn).map { "seed \(scenario.seed): \($0)" }
                }
                return found
            }
        }

        // Assert
        #expect(failures.isEmpty, "\(failures.prefix(3).joined(separator: "\n\n"))")
    }

    /// At `MergeSite.liveEnd` every island holding a known event of the batch is spliced into main after its
    /// last item: over 1,000 island-heavy scenarios of 30 operations (islands from permalinks, sync responses overlapping them or
    /// built before the permalink was opened) no batch event stays in an island after a sync, no gapless hole
    /// appears between main's previous end and the spliced events, and the store matches the model
    /// (R2-INTEGRITY-01).
    @Test func syncBatchEventsAlwaysLandInMain() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        let scenarios = (0..<1_000).map { MergeScenario(mix: .islandHeavy, seed: 0x1A_0000 + UInt64($0), operations: 30) }

        // Act
        var failures: [String] = []
        for chunk in stride(from: 0, to: scenarios.count, by: 100) {
            let batch = Array(scenarios[chunk..<min(chunk + 100, scenarios.count)])
            failures += try await fixture.write { txn throws(StoreFailure) in
                var found: [String] = []
                for scenario in batch {
                    found += try scenario.run(&txn).map { "seed \(scenario.seed): \($0)" }
                }
                return found
            }
        }

        // Assert
        #expect(failures.isEmpty, "\(failures.prefix(3).joined(separator: "\n\n"))")
    }
}
