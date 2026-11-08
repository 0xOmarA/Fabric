import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// AA 14's report legs (agent access 14; owner decision 18, docs/TESTING.md rule 4): an agent-role `FabricHost` on the
/// system clocks against tuwunel, with agent access on or off, measured over real time for the release report. Each
/// figure is A/B against the same agent with `--agent-access off`, so the report reads what agent access adds: AA-B1's
/// idle CPU over 10 minutes and footprint (`access.idle`), AA-B2's with four clients connected and idle
/// (`access.connectedIdle`; the clients are connected, not approved, since an approval changes nothing the agent holds
/// while no call is made and needs an app host the window would then include), AA-B11's footprint of 16 connections (`access.connect`) and AA-B13's resident agent with no
/// account (`access.resident`). What gates the same rows is counted in `Counts/` (`AgentAccessIdleCountTests`,
/// `AgentAccessConnectionCountTests`); nothing here fails on a number. Only `scripts/test.sh report` runs it
/// (`.reportRun`); a run still fails when a host does not start or a client does not connect.
@Suite(.serialized, .scratchDirectory, .reportRun)
struct AgentAccessReportTests {
    /// AA-B1 `access.idle`: the agent owning alice's account, idle for 10 minutes with the listener up and no client,
    /// against the same agent with agent access off: the CPU share of each, in parts per million, and the footprint
    /// after each window, in bytes.
    @Test func idleAgentWithAndWithoutAccessReport() async throws {
        // Arrange
        let window: Duration = .seconds(600)

        // Act
        let off = try await AccessIdleReportRun.measure(access: .off, clients: 0, accounts: .owned, window: window)
        let on = try await AccessIdleReportRun.measure(access: .on, clients: 0, accounts: .owned, window: window)

        // Assert
        #expect(on.listening)
        try ReportRun.record(try ReportFigure(scenario: "access.idle.cpuOff", unit: .partsPerMillion, samples: [off.cpuPartsPerMillion]))
        try ReportRun.record(
            try ReportFigure(scenario: "access.idle.cpu", unit: .partsPerMillion, samples: [on.cpuPartsPerMillion], target: FigureTarget(.median, limit: 1_000)))
        try ReportRun.record(try ReportFigure(scenario: "access.idle.footprintOff", unit: .bytes, samples: [off.footprint]))
        try ReportRun.record(
            try ReportFigure(
                scenario: "access.idle.footprintShare", unit: .bytes, samples: [on.footprint - off.footprint],
                target: FigureTarget(.median, limit: 367_002)))
    }

    /// AA-B2 `access.connectedIdle`: the same agent with four clients connected and idle for 10 minutes.
    @Test func connectedIdleClientsReport() async throws {
        // Arrange
        let window: Duration = .seconds(600)

        // Act
        let connected = try await AccessIdleReportRun.measure(access: .on, clients: 4, accounts: .owned, window: window)

        // Assert
        #expect(connected.listening)
        try ReportRun.record(
            try ReportFigure(
                scenario: "access.connectedIdle.cpu", unit: .partsPerMillion, samples: [connected.cpuPartsPerMillion],
                target: FigureTarget(.median, limit: 1_000)))
    }

    /// AA-B11 `access.connect`: the footprint 16 connected clients add to the idle agent.
    @Test func sixteenConnectionsFootprintReport() async throws {
        // Arrange
        let window: Duration = .seconds(60)

        // Act
        let none = try await AccessIdleReportRun.measure(access: .on, clients: 0, accounts: .owned, window: window)
        let sixteen = try await AccessIdleReportRun.measure(access: .on, clients: 16, accounts: .owned, window: window)

        // Assert
        #expect(sixteen.listening)
        try ReportRun.record(
            try ReportFigure(
                scenario: "access.connect.footprint", unit: .bytes, samples: [sixteen.footprint - none.footprint],
                target: FigureTarget(.median, limit: 2 * 1_024 * 1_024)))
    }

    /// AA-B13 `access.resident`: the agent default-on keeps resident with no account, idle for 10 minutes: its CPU share
    /// and footprint, against no agent process at all.
    @Test func residentAgentWithoutAccountsReport() async throws {
        // Arrange
        let window: Duration = .seconds(600)

        // Act
        let resident = try await AccessIdleReportRun.measure(access: .on, clients: 0, accounts: .none, window: window)

        // Assert
        #expect(resident.listening)
        try ReportRun.record(try ReportFigure(scenario: "access.resident.cpu", unit: .partsPerMillion, samples: [resident.cpuPartsPerMillion]))
        try ReportRun.record(try ReportFigure(scenario: "access.resident.footprint", unit: .bytes, samples: [resident.footprint]))
    }
}

/// One report window of an agent-role host on the system clocks (agent access 14's report legs).
enum AccessIdleReportRun {
    /// Launches an agent with `access`, signs alice in through it when `accounts` is `.owned`, connects `clients` clients
    /// through the shipped relay when agent access is on, and measures the agent's CPU over `window` and its footprint
    /// at the end.
    static func measure(access: IdleAccess, clients: Int, accounts: IdleAccount, window: Duration) async throws -> AccessIdleReport {
        try await SystemScenario.with { scenario in
            let preferences = try await DevicePreferences.open(FabricPaths(root: scenario.root), profile: .host, signals: SilentSignals())
            try await preferences.setAgentAccess(.on)
            let agent = try await scenario.launch(.agent, arguments: access.arguments)
            if case .owned = accounts {
                let account = try await scenario.signIn("alice", through: agent)
                _ = try await agent.waitForOwning(account.key)
            }
            var peers: [MCPClientPeer] = []
            var listening = false
            if case .on = access {
                let event = try await agent.next(event: "accessListening") { _ in true }
                guard let port = UInt16(exactly: try event.data.decode(Int64.self, at: "port")) else {
                    throw AccessServerStartFailure.failed("accessListening named no TCP port")
                }
                listening = true
                for number in 0..<clients {
                    let peer = try await MCPClientPeer.start()
                    try await peer.connect(.relay(host: try HostBinary.built.url(), port: port, identity: "report-\(number)"), era: .modern)
                    peers.append(peer)
                }
            }
            let idle = try await IdleMeasurement.measure(agent.pid, proxy: scenario.proxy, for: window)
            let footprint = try await agent.footprintReading().bytes
            for peer in peers {
                try await peer.disconnect()
                await peer.stop()
            }
            return AccessIdleReport(listening: listening, cpuPartsPerMillion: Int64(idle.cpuShare * 1_000_000), footprint: footprint)
        }
    }
}

/// What one report window measured.
struct AccessIdleReport: Sendable {
    /// Whether the agent's access listener came up.
    let listening: Bool
    /// The agent's CPU share over the window, in parts per million.
    let cpuPartsPerMillion: Int64
    /// The agent's footprint at the window's end, in bytes.
    let footprint: Int64
}
