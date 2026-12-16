import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// AA 14's report legs (agent access 14; owner decision 18, docs/TESTING.md rule 4): an agent-role `FabricHost` on the
/// system clocks against tuwunel, with agent access on or off, measured over real time for the release report. Each
/// figure is A/B against the same agent with `--agent-access off`, so the report reads what agent access adds: AA-B1's
/// idle CPU over 10 minutes and footprint (`access.idle`), AA-B2's with four clients connected and idle
/// (`access.connectedIdle`; the clients are connected, not approved, since an approval changes nothing the agent holds
/// while no call is made and needs an app host the window would then include), AA-B11's footprint of 16 connections
/// (`access.connect`, read in one agent before and after they connect) and AA-B13's resident agent in both of its
/// standings, with no account and serving on demand with background delivery off (`access.resident`). What gates the same rows is counted in `Counts/` (`AgentAccessIdleCountTests`,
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

    /// AA-B11 `access.connect`: the footprint 16 connected clients add to the idle agent, read in the one agent after a
    /// minute idle with no client and again after a minute with the 16 connected, so no difference between two agent
    /// processes' heaps enters the figure.
    @Test func sixteenConnectionsFootprintReport() async throws {
        // Arrange
        let window: Duration = .seconds(60)

        // Act
        let sixteen = try await AccessIdleReportRun.measure(access: .on, clients: 16, accounts: .owned, window: window, idleFirst: window)

        // Assert
        #expect(sixteen.listening)
        try ReportRun.record(
            try ReportFigure(
                scenario: "access.connect.footprint", unit: .bytes, samples: [sixteen.footprint - (sixteen.footprintBeforeClients ?? 0)],
                target: FigureTarget(.median, limit: 2 * 1_024 * 1_024)))
    }

    /// AA-B13 `access.resident`: the agent default-on keeps resident where there was no process before, idle for 10
    /// minutes in each standing, with no account (`serving(.noAccounts)`) and with alice's account signed in by an app
    /// that quit with background delivery off (`serving(.onDemand)`): its CPU share, its footprint and its requests over
    /// the window (its network wakeups), each against no agent process at all, which costs nothing.
    @Test func residentAgentWithoutAccountsReport() async throws {
        // Arrange
        let window: Duration = .seconds(600)

        // Act
        let noAccounts = try await AccessIdleReportRun.measure(access: .on, clients: 0, accounts: .none, window: window)
        let onDemand = try await AccessIdleReportRun.measure(access: .on, clients: 0, accounts: .signedInByAnAppWithDeliveryOff, window: window)

        // Assert
        #expect(noAccounts.listening)
        #expect(onDemand.listening)
        try ReportRun.record(try ReportFigure(scenario: "access.resident.cpu", unit: .partsPerMillion, samples: [noAccounts.cpuPartsPerMillion]))
        try ReportRun.record(try ReportFigure(scenario: "access.resident.footprint", unit: .bytes, samples: [noAccounts.footprint]))
        try ReportRun.record(try ReportFigure(scenario: "access.resident.requests", unit: .count, samples: [Int64(noAccounts.requests)]))
        try ReportRun.record(try ReportFigure(scenario: "access.resident.onDemand.cpu", unit: .partsPerMillion, samples: [onDemand.cpuPartsPerMillion]))
        try ReportRun.record(try ReportFigure(scenario: "access.resident.onDemand.footprint", unit: .bytes, samples: [onDemand.footprint]))
        try ReportRun.record(try ReportFigure(scenario: "access.resident.onDemand.requests", unit: .count, samples: [Int64(onDemand.requests)]))
    }
}

/// One report window of an agent-role host on the system clocks (agent access 14's report legs).
enum AccessIdleReportRun {
    /// Launches an agent with `access`, signs alice in through it when `accounts` is `.owned` (or through an app host
    /// that then quits, with background delivery off, when it is `.signedInByAnAppWithDeliveryOff`), connects `clients`
    /// clients through the shipped relay when agent access is on, and measures the agent's CPU and requests over
    /// `window` and its footprint at the end. With `idleFirst` the agent first idles that long with no client and its
    /// footprint is read before the clients connect.
    static func measure(
        access: IdleAccess, clients: Int, accounts: IdleAccount, window: Duration, idleFirst: Duration? = nil
    ) async throws -> AccessIdleReport {
        try await SystemScenario.with { scenario in
            let preferences = try await DevicePreferences.open(FabricPaths(root: scenario.root), profile: .host, signals: LocalOnlySignals())
            try await preferences.setAgentAccess(.on)
            if case .signedInByAnAppWithDeliveryOff = accounts {
                try await preferences.setBackgroundDelivery(.off)
                let app = try await scenario.launch(.app)
                let account = try await scenario.signIn("alice", through: app)
                _ = try await app.waitForOwning(account.key)
                try await app.quit()
            }
            let agent = try await scenario.launch(.agent, arguments: access.arguments)
            if case .owned = accounts {
                let account = try await scenario.signIn("alice", through: agent)
                _ = try await agent.waitForOwning(account.key)
            }
            var peers: [MCPClientPeer] = []
            var listening = false
            var footprintBeforeClients: Int64?
            if case .on = access {
                let event = try await agent.next(event: "accessListening") { _ in true }
                guard let port = UInt16(exactly: try event.data.decode(Int64.self, at: "port")) else {
                    throw AccessServerStartFailure.failed("accessListening named no TCP port")
                }
                listening = true
                if let idleFirst {
                    _ = try await IdleMeasurement.measure(agent.pid, proxy: scenario.proxy, for: idleFirst)
                    footprintBeforeClients = try await agent.footprintReading().bytes
                }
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
            return AccessIdleReport(
                listening: listening, cpuPartsPerMillion: Int64(idle.cpuShare * 1_000_000), requests: idle.requests.count, footprint: footprint,
                footprintBeforeClients: footprintBeforeClients)
        }
    }
}

/// What one report window measured.
struct AccessIdleReport: Sendable {
    /// Whether the agent's access listener came up.
    let listening: Bool
    /// The agent's CPU share over the window, in parts per million.
    let cpuPartsPerMillion: Int64
    /// The requests the agent started over the window.
    let requests: Int
    /// The agent's footprint at the window's end, in bytes.
    let footprint: Int64
    /// The agent's footprint before its clients connected, in bytes, when the run idled first.
    let footprintBeforeClients: Int64?
}
