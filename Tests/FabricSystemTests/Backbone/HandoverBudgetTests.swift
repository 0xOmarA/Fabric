import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Handover budgets between two `FabricHost` processes (backbone 3.3, 9.1; C11, C52; attacks R3-PERFORMANCE-01,
/// R3-PERFORMANCE-10): the agent's yield to a launching app and a killed owner's replacement. They assert wall-clock
/// budgets, so this is a Budget suite: `scripts/test.sh bench` runs it alone from a release build.
@Suite(.serialized, .scratchDirectory)
struct HandoverBudgetTests {
    /// BB-A2's budget: when the owning app is killed, the agent, standing by on `app.lock`, acquires within a second of
    /// the kill with the next generation (the kernel releases both locks at the app's death).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func killedOwnerIsReplacedWithinOneSecond() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("killed", through: agent)
            let first = try await agent.waitForOwning(account.key)
            let app = try await scenario.launch(.app)
            let second = try await app.waitForOwning(account.key)
            try await agent.waitForState("observing", of: account.key, skipping: 2)

            // Act
            try await app.kill()
            let killed = ContinuousClock.now
            let third = try await agent.waitForOwning(account.key, after: first, timeout: .seconds(30))
            let takeover = ContinuousClock.now - killed

            // Assert
            #expect(second == first + 1)
            #expect(third == second + 1)
            #expect(takeover < .seconds(1))
        }
    }
}
