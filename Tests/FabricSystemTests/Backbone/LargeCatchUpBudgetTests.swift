import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The budgets of a large catch-up applied by the agent role (backbone 9.1; DC 6.3, 6.4; C20, C76; attacks R1-P3): every
/// transaction under 200 ms and the agent's footprint under 40 MB. They are wall-clock and footprint budgets of a
/// release build, so this is a Budget suite: `scripts/test.sh bench` runs it alone from a release build. The kills of
/// BB-A22 need the debug crash points and are `LargeCatchUpSystemTests`.
@Suite(.serialized, .scratchDirectory)
struct LargeCatchUpBudgetTests {
    /// BB-A22's budgets: one agent applies `LargeCatchUp`'s catch-up (1,500 rooms of 20 messages, 3,000 room keys, a
    /// join inflated to 40,000 members, a muting push rule). Every `store.transaction` signpost of the agent is under
    /// 200 ms (the signpost is Fabric's own measurement around `BEGIN` to `COMMIT`: a weaker oracle) and its physical
    /// footprint, sampled every half second, stays under 40 MB (the shared notification center of the test double is
    /// read by the agent's presenter, a cost the production presenter does not have, so the bound is checked on the
    /// whole process as the budget states it).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(90)))
    func largeCatchUpStaysWithinItsTransactionAndFootprintBudgets() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let catchUp = try await LargeCatchUp.prepare(scenario)
            let signposts = try await SignpostCapture.start(folder: scenario.folder)
            try await CatchUpRooms.inflateJoin(catchUp.joinRoom, members: 40_000, scenario: scenario)

            // Act
            let agent = try await scenario.launch(.agent)
            let sampler = FootprintSampler()
            let sampling = RunFlag()
            let footprint = Task { try await sampler.sample(agent.pid, every: .milliseconds(500), while: sampling) }
            try await agent.waitForOwning(catchUp.account.key)
            try await catchUp.waitUntilApplied(by: agent, scenario: scenario)
            await sampling.stop()
            try await footprint.value
            let transactions = signposts.intervals(named: "store.transaction", of: agent.pid)
            await signposts.stop()
            let peak = await sampler.peak

            // Assert
            #expect(!transactions.isEmpty)
            #expect(transactions.allSatisfy { $0 < .milliseconds(200) }, "slowest transaction: \(transactions.max() ?? .zero)")
            #expect(peak > 0)
            #expect(peak < 40 * 1_024 * 1_024, "peak footprint: \(peak) bytes")
        }
    }
}
