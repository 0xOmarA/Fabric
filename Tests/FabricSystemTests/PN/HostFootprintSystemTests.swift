import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The `footprint` control line (PN 4.3) that PN-S28 and PN-S28c sample instead of running a tool against the host:
/// it must answer the host's own `phys_footprint` and its lifetime maximum, consistently, before and after the host
/// takes on an account. The kernel moves its lifetime maximum late, so the host folds every footprint it reads into
/// the maximum it answers (CR-W13-6); without the fold, an answer can show `bytes` a page or more above the maximum.
@Suite(.serialized, .scratchDirectory)
struct HostFootprintSystemTests {
    /// An agent host's footprint line answers a figure a running Swift process can have, never above its lifetime
    /// maximum, and the maximum never falls when the host signs in and owns an account.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func agentHostReportsItsOwnFootprintWithinItsLifetimeMaximumAcrossASignIn() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let before = try await agent.footprintReading()

            // Act
            let account = try await scenario.signIn("footprint", through: agent)
            _ = try await agent.waitForOwning(account.key)
            let after = try await agent.footprintReading()

            // Assert
            #expect(before.bytes > 1_024 * 1_024, "footprint before sign-in: \(before)")
            #expect(before.bytes < 1_024 * 1_024 * 1_024, "footprint before sign-in: \(before)")
            #expect(before.lifetimeMaximum >= before.bytes, "before sign-in: \(before)")
            #expect(after.lifetimeMaximum >= after.bytes, "after sign-in: \(after)")
            #expect(after.lifetimeMaximum >= before.lifetimeMaximum, "before \(before), after \(after)")
        }
    }
}
