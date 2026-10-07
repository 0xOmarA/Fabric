import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// PN-S28c's ten-minute variant in the system suite (PN 4.2; R3-PERFORMANCE-02): the accelerated agent host's
/// footprint has no time-driven growth over the schedule of `HostSoak`.
@Suite(.serialized, .scratchDirectory)
struct HostSoakSystemTests {
    /// PN-S28c (10 minutes): every minute's footprint of the accelerated agent host stays under 40 MB, and the median of
    /// the last three samples exceeds the median of the first three after a two-minute warm-up by at most 1 MB (the
    /// long suite's hourly slope bound needs the two-hour run; over ten minutes this weaker bound is what the samples
    /// can resolve).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func hostIdleSoakHasNoTimeDrivenGrowth() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let duration = Duration.seconds(600)

            // Act
            let samples = try await HostSoak.run(scenario, for: duration)
            let settled = samples.dropFirst(2)
            let growth = HostSoak.median(settled.suffix(3)) - HostSoak.median(settled.prefix(3))

            // Assert
            #expect(samples.count >= 9)
            #expect(samples.allSatisfy { $0 < 40 * 1_024 * 1_024 })
            #expect(growth <= 1_024 * 1_024)
        }
    }
}

/// PN-S28c's long variant (PN 4.2), run by `scripts/test.sh long`.
@Suite(.serialized, .scratchDirectory)
struct HostSoakLongTests {
    /// PN-S28c (2 hours): every minute's footprint of the accelerated agent host stays under 40 MB, and the least-squares
    /// growth over the last hour stays under 1 MB per hour.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(140)))
    func hostIdleSoakHasNoTimeDrivenGrowth() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let duration = Duration.seconds(7_200)

            // Act
            let samples = try await HostSoak.run(scenario, for: duration)
            let slope = HostSoak.slopePerHour(Array(samples.suffix(60)))

            // Assert
            #expect(samples.count >= 110)
            #expect(samples.allSatisfy { $0 < 40 * 1_024 * 1_024 })
            #expect(slope < 1_024 * 1_024)
        }
    }
}
