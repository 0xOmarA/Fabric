import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// PN-S28's 10,000-event variant in the `system` suite (PN 4.2): an agent-role `FabricHost` owns one account while nio
/// sends 10,000 events into 100 rooms, handing the account to an app-role host and back every 500 events, once with a
/// 5 MB catch-up waiting for it; then it idles. The footprint and idle-CPU bounds of the same run are release budgets
/// and run in `AgentSoakBudgetTests`.
@Suite(.serialized, .scratchDirectory)
struct AgentSoakSystemTests {
    /// PN-S28 (`system` variant): after every handover nothing of the agent's previous lease is left (the host's lease
    /// census, weak references), and over a 3-minute idle window the agent makes no request but its long polls, at most
    /// one held poll per 30 s period (PN 1.15).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(30)))
    func agentLeavesNoPreviousLeaseAndOnlyLongPollsOverTenThousandEventsAndTwentyHandovers() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let plan = SoakPlan.system(idle: .seconds(180))

            // Act
            let run = try await HostSoakRun.run(plan, scenario: scenario)

            // Assert
            #expect(run.rounds.count == plan.handovers)
            #expect(run.rounds.allSatisfy { $0.leftovers.isEmpty }, "owner components outlived their lease: \(run.rounds.flatMap(\.leftovers))")
            #expect(run.rounds.map(\.currentGenerations.count) == Array(repeating: 1, count: plan.handovers))
            #expect(Set(run.rounds.flatMap(\.currentGenerations)).count == plan.handovers)
            #expect(run.idle.others.isEmpty, "idle requests other than /sync long polls: \(run.idle.others)")
            #expect(run.idle.heldPolls >= 1)
            #expect(run.idle.heldPolls <= run.idle.allowedHeldPolls, "held long polls: \(run.idle.heldPolls)")
            #expect(run.idle.earlyPolls <= run.idle.heldPolls + 1, "early long polls: \(run.idle.earlyPolls)")
        }
    }
}

/// PN-S28's 10,000-event variant against its release budgets (backbone 9.1, PN 1.15), run by `scripts/test.sh bench`
/// from a release build: the agent host's footprint after every batch stays under 40 MB and over the 10-minute idle
/// window it uses under 0.1% CPU. Weaker oracle than the long run: the host's footprint includes the test host's
/// control channel and the recording presenter's shared notification-center file, and ten thousand events cannot
/// resolve PN's slope bound, so only the 40 MB bound is checked.
@Suite(.serialized, .scratchDirectory)
struct AgentSoakBudgetTests {
    /// PN-S28 (`system` variant, release budgets): footprint and idle CPU.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(40)))
    func agentStaysWithinFootprintAndIdleCpuOverTenThousandEvents() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let plan = SoakPlan.system(idle: .seconds(600))

            // Act
            let run = try await HostSoakRun.run(plan, scenario: scenario)

            // Assert
            #expect(run.rounds.count == plan.handovers)
            #expect(run.rounds.allSatisfy { $0.footprint < 40 * 1_024 * 1_024 }, "footprints: \(run.rounds.map(\.footprint))")
            #expect(run.idle.cpuShare < 0.001, "idle CPU \(run.idle.cpu) over \(run.idle.window)")
        }
    }
}

/// PN-S28's schedule against an agent-role `FabricHost`: each batch stored, the footprint read (the host's own figure
/// from its `footprint` line, so no tool inspects the host from outside), a handover to an app-role host and back (the
/// middle one with the catch-up), the census read once the agent owns the account again; then a last batch and, once
/// the agent has posted its notifications, the idle window. Started when the batch was only stored, the window began
/// with the agent still presenting a hundred notifications, and that work, not idleness, decided much of the 0.1% it
/// used: with one build, from the batch's storage the agent used 0.25 s to 0.64 s over the 10 minutes, depending on how
/// much of the presentation fell inside them (W13.1 fix round 1).
enum HostSoakRun {
    /// Runs `plan` in `scenario`.
    static func run(_ plan: SoakPlan, scenario: SystemScenario) async throws -> SoakRun {
        let agent = try await scenario.launch(.agent)
        let account = try await scenario.signIn("soak", through: agent)
        let first = try await agent.waitForOwning(account.key)
        return try await SoakTraffic.with(plan, scenario: scenario, user: account.user) { traffic in
            var rounds: [SoakRound] = []
            var generation = first
            for handover in 0..<plan.handovers {
                let newest = try await traffic.send(perRoom: plan.perRoomPerHandover, label: "batch \(handover)")
                try await agent.waitForStored(newest, account: account.key)
                let footprint = try await agent.ownFootprint()
                let app = try await scenario.launch(.app)
                try await app.waitForOwning(account.key)
                if handover == plan.catchUpHandover {
                    try await SoakCatchUp.handBack(from: app, traffic: traffic, plan: plan, scenario: scenario)
                } else {
                    try await app.quit()
                }
                generation = try await agent.waitForOwning(account.key, after: generation, timeout: .seconds(120))
                let leftovers = try await agent.leftoverLeases()
                let current = try await agent.leases().filter { !$0.ended }.map(\.generation)
                rounds.append(SoakRound(footprint: footprint, leftovers: leftovers, currentGenerations: current))
            }
            try await agent.waitForStored(try await traffic.send(perRoom: 1, label: "settle"), account: account.key)
            try await CenterRecords(file: scenario.center).waitForEvents(traffic.rooms.indices.map { "settle room \($0) message 0" }, timeout: .seconds(120))
            return SoakRun(rounds: rounds, idle: try await IdleMeasurement.measure(agent.pid, proxy: scenario.proxy, for: plan.idle))
        }
    }
}

/// What one handover of the soak measured.
struct SoakRound: Sendable {
    /// The agent's footprint after its batch, in bytes.
    let footprint: Int64
    /// The agent's ended leases that still had live owner components once it owned the account again.
    let leftovers: [LeaseReport]
    /// The generations of the leases the agent's census held as running then (the new lease alone).
    let currentGenerations: [Int64]
}

/// What the whole soak measured.
struct SoakRun: Sendable {
    /// One entry per handover.
    let rounds: [SoakRound]
    /// The idle window at the end.
    let idle: IdleMeasurement
}
