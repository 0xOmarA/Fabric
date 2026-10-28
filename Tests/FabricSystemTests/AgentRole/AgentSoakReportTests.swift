import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// PN-S28's 10,000-event soak of an agent-role `FabricHost` as release-report figures (backbone 9.1 agent rows,
/// PN 1.15; owner decision 18, docs/TESTING.md rule 4): the agent's footprint after every batch (target 40 MB for
/// every sample, read on the p99, which of 20 samples is the largest) and its CPU share over a 10-minute idle window
/// (target 0.1%). It replaces the deleted `AgentSoakBudgetTests`, whose readings were load-dependent oracles. What
/// gates the same rows is counted elsewhere: the resource census and idle-request tests of S-IDLE-RESIDUE (armed
/// timers, requests and rows after simulated hours, nothing left of a lease after a handover). The run still fails
/// when a batch is not placed or a handover does not complete. Only `scripts/test.sh report` runs it (`.reportRun`).
@Suite(.serialized, .scratchDirectory, .reportRun)
struct AgentSoakReportTests {
    /// nio sends 10,000 events into 100 rooms while the agent owns the account; every 500 events the account goes to an
    /// app-role host and back (the middle handover with a 5 MB catch-up waiting); then the agent idles 10 minutes.
    @Test(.reservedServerSlots(1))
    func agentFootprintAndIdleCpuOverTenThousandEventsReport() async throws {
        let run = try await SystemScenario.with { scenario in
            // Arrange
            let plan = SoakPlan.system(idle: .seconds(600))

            // Act
            return try await AgentSoakReportRun.run(plan, scenario: scenario)
        }

        // Assert
        #expect(run.footprints.count == SoakPlan.system(idle: .seconds(600)).handovers)
        try ReportRun.record(
            try ReportFigure(scenario: "agent.soakFootprint", unit: .bytes, samples: run.footprints, target: FigureTarget(.p99, limit: 40 * 1_024 * 1_024)))
        try ReportRun.record(
            try ReportFigure(scenario: "agent.idleCpu", unit: .partsPerMillion, samples: [run.idleCpuPartsPerMillion], target: FigureTarget(.median, limit: 1_000)))
    }
}

/// PN-S28's schedule against an agent-role `FabricHost`, reading only what the report needs: each batch placed, the
/// host's footprint read from its own `footprint` line, a handover to an app-role host and back (the middle one with
/// the catch-up), then a last batch and, once its notifications are posted, the idle window measured by `ps` and the
/// proxy's log (`IdleMeasurement`).
enum AgentSoakReportRun {
    /// Runs `plan` in `scenario`.
    static func run(_ plan: SoakPlan, scenario: SystemScenario) async throws -> AgentSoakReport {
        let agent = try await scenario.launch(.agent)
        let account = try await scenario.signIn("soak", through: agent)
        let first = try await agent.waitForOwning(account.key)
        return try await SoakTraffic.with(plan, scenario: scenario, user: account.user) { traffic in
            var footprints: [Int64] = []
            var generation = first
            for handover in 0..<plan.handovers {
                let newest = try await traffic.send(perRoom: plan.perRoomPerHandover, label: "batch \(handover)")
                try await scenario.waitForPlaced(newest, account: account, through: agent, timeout: .seconds(600))
                footprints.append(try await agent.footprintReading().bytes)
                let app = try await scenario.launch(.app)
                _ = try await app.waitForOwning(account.key)
                if handover == plan.catchUpHandover {
                    try await SoakCatchUp.handBack(from: app, traffic: traffic, plan: plan, scenario: scenario)
                } else {
                    try await app.quit()
                }
                generation = try await agent.waitForOwning(account.key, after: generation, timeout: .seconds(120))
            }
            let settle = try await traffic.send(perRoom: 1, label: "settle")
            try await scenario.waitForPlaced(settle, account: account, through: agent, timeout: .seconds(600))
            try await CenterRecords(file: scenario.center).waitForEvents(traffic.rooms.indices.map { "settle room \($0) message 0" }, timeout: .seconds(120))
            let idle = try await IdleMeasurement.measure(agent.pid, proxy: scenario.proxy, for: plan.idle)
            return AgentSoakReport(footprints: footprints, idleCpuPartsPerMillion: Int64(idle.cpuShare * 1_000_000))
        }
    }
}

/// What the soak reports.
struct AgentSoakReport: Sendable {
    /// The agent's footprint after each batch, in bytes.
    let footprints: [Int64]
    /// Its CPU share over the idle window, in parts per million.
    let idleCpuPartsPerMillion: Int64
}
