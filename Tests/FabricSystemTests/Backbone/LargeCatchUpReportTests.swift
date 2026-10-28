import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The large catch-up's agent footprint and handover time as release-report figures (backbone 9.1 agent footprint and
/// handover rows, BB-A22; owner decision 18, docs/TESTING.md rule 4). It replaces the deleted `LargeCatchUpBudgetTests`,
/// whose footprint, transaction-time and handover-time oracles depended on the machine's load. What gates BB-A22 is
/// counted: S-CATCHUP's large catch-up at its thresholds plus one (transactions per segment, rows per transaction,
/// resumption after a halt) and S-HANDOVER's enumerated handovers.
///
/// Weaker than the deleted suite, and said so in the report: the catch-up is the seeded large account's (`LargeAccount`:
/// 3,000 rooms, 200 encrypted rooms of 300 members, a recent message in each), not BB-A22's proxy-inflated join, and a
/// handover is timed from the app host's launch (process start included) to its `owning` event. The run still fails
/// when the agent never catches up or a handover never completes. Only `scripts/test.sh report` runs it (`.reportRun`).
@Suite(.serialized, .scratchDirectory, .reportRun)
struct LargeCatchUpReportTests {
    /// Handovers timed.
    private static let handovers = 20

    /// The agent provisions the large account and catches up until a fresh message is placed; its lifetime maximum
    /// footprint is read (target 40 MB). Then twenty times an app host launches while the agent owns and idles, and the
    /// time to the app's `owning` is taken (target p95 300 ms), the app quitting and the agent owning again in between.
    @Test(.reservedServerSlots(1))
    func largeCatchUpFootprintAndHandoverReport() async throws {
        // Arrange
        let large = try await LargeAccount.prepare(suite: "system")

        // Act
        let run = try await SystemScenario.with(variant: large.variant) { scenario in
            try await LargeCatchUpReportRun.run(large.manifest, in: scenario, handovers: Self.handovers)
        }

        // Assert
        #expect(run.handovers.count == Self.handovers)
        try ReportRun.record(
            try ReportFigure(scenario: "agent.largeCatchUpFootprint", unit: .bytes, samples: [run.peakFootprint], target: FigureTarget(.median, limit: 40 * 1_024 * 1_024)))
        try ReportRun.record(
            try ReportFigure(scenario: "handover.appLaunchToOwning", durations: run.handovers, target: FigureTarget(.p95, limit: 300_000_000)))
    }
}

/// The large catch-up and the handovers after it.
enum LargeCatchUpReportRun {
    /// Runs the catch-up of `manifest`'s account in `scenario`, then `handovers` app launches.
    static func run(_ manifest: LargeAccountManifest, in scenario: SystemScenario, handovers: Int) async throws -> LargeCatchUpReport {
        let agent = try await scenario.launch(.agent)
        let account = try await agent.provision(manifest.main, homeserver: scenario.homeserver)
        var agentGeneration = try await agent.waitForOwning(account.key, timeout: .seconds(600))
        let fresh = try await scenario.sendDirect(
            "m.room.message", ["msgtype": "m.text", "body": "caught up"], to: manifest.directRooms[0], as: manifest.peer)
        try await scenario.waitForPlaced([fresh], account: account, through: agent, timeout: .seconds(1_200))
        let peak = try await agent.footprintReading().lifetimeMaximum
        var samples: [Duration] = []
        for _ in 0..<handovers {
            let start = ContinuousClock.now
            let app = try await scenario.launch(.app)
            let appGeneration = try await app.waitForOwning(account.key, after: agentGeneration, timeout: .seconds(120))
            samples.append(start.duration(to: ContinuousClock.now))
            try await app.quit()
            agentGeneration = try await agent.waitForOwning(account.key, after: appGeneration, timeout: .seconds(120))
        }
        return LargeCatchUpReport(peakFootprint: peak, handovers: samples)
    }
}

/// What the large catch-up reports.
struct LargeCatchUpReport: Sendable {
    /// The agent's lifetime maximum footprint through the catch-up, in bytes.
    let peakFootprint: Int64
    /// Each app launch's time to `owning`.
    let handovers: [Duration]
}
