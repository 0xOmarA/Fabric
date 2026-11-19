import FabricCore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Shrinks failing wide histories to their fewest writes (`WideReplay.shrink`), for a finding's named case. It runs
/// only when `WIDE_SHRINK_SEEDS` names seeds (`WIDE_SHRINK_SEEDS=64,242 WIDE_SHRINK_STEPS=60`), and reports each
/// seed's shrunk writes as an issue, so the run's log carries them.
@Suite(.scratchDirectory, .enabled(if: ProcessInfo.processInfo.environment["WIDE_SHRINK_SEEDS"] != nil))
struct UnreadWideHistoryShrinkTests {
    /// The seeds to shrink.
    static var seeds: [UInt64] {
        (ProcessInfo.processInfo.environment["WIDE_SHRINK_SEEDS"] ?? "").split(separator: ",").compactMap { UInt64($0) }
    }

    /// The steps each history runs before it is shrunk.
    static var steps: Int {
        Int(ProcessInfo.processInfo.environment["WIDE_SHRINK_STEPS"] ?? "") ?? UnreadWideHistoryTests.steps
    }

    /// Runs each seed's history, shrinks its writes and reports them.
    @Test func shrinkFailingSeeds() async throws {
        // Arrange
        var reports: [String] = []

        // Act
        for seed in Self.seeds {
            var script = try await WideUnreadScript.start(seed: seed)
            for _ in 0..<Self.steps {
                _ = try await script.step()
            }
            let shrunk = await WideReplay.shrink(script.ops)
            var failing = 0
            for _ in 0..<10 {
                if await WideReplay.firstMismatch(shrunk) != nil {
                    failing += 1
                }
            }
            reports.append("seed \(seed): \(shrunk.count) writes, \(failing) of 10 replays fail: \(shrunk.map(\.description).joined(separator: " → "))")
        }

        // Assert
        #expect(reports.isEmpty, "\(reports.joined(separator: "\n"))")
    }
}
