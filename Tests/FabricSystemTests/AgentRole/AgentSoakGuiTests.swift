import FabricCore
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The soaks of the bundled agent role (PN-S28, PN-S28b; backbone 9.1): the shipped executable in its agent role,
/// started by launchd, with the real `UserNotificationPresenter`, `AgentRole`'s run loop and its autorelease pools,
/// handing the account over to an app-role host and back again and again.
///
/// They run in the `gui` suite only (`scripts/test.sh gui --opt-in`, hours long, the owner at the Mac). The scale can be
/// lowered for a trial run with `FABRIC_SOAK_MINUTES` and `FABRIC_SOAK_EVENTS`; the budgets apply to the full scale.
@Suite(.scratchDirectory, .serialized, .reservedServerSlots(1), .timeLimit(.minutes(600)), .enabled(if: GuiSuite.isOptedIn))
struct AgentSoakGuiTests {
    /// PN-S28b `agentIdleSoakHasNoTimeDrivenGrowth`: under accelerated timing (the safety pass every 300 ms) the agent
    /// owns one account for two hours of real time with no events, handing it to an app-role host and back every two
    /// minutes; its footprint, sampled every minute, stays under 40 MB, and the least-squares growth over the last hour
    /// stays under 1 MB per hour. Weaker oracle: the bundled agent observes the Mac's real sleep, wake and path events,
    /// which a test cannot inject, so the soak's sleep, wake and path changes of PN 4.2 are not part of this run
    /// (PN-S28c covers them under `FabricHost`).
    @Test func agentIdleSoakHasNoTimeDrivenGrowth() async throws {
        // Arrange
        let minutes = SoakScale.minutes
        let megabyte = 1_024.0 * 1_024.0

        // Act
        let samples = try await BundledAgentScenario.with(environment: ["FABRIC_TIMING": "accelerated"], keepAlive: true) { context in
            var samples: [FootprintSample] = []
            let start = ContinuousClock.now
            for minute in 0..<minutes {
                if minute % 2 == 1 {
                    let app = try await context.scenario.launch(.app)
                    _ = try await app.waitForOwning(context.account.key)
                    try await app.quit()
                    try await context.waitUntilOwning()
                }
                let pid = try await context.root.waitForPhase(.running, build: context.bundle.build)
                samples.append(FootprintSample(at: start.duration(to: ContinuousClock.now), bytes: try AgentFootprint.measure(pid).bytes))
                try await Task.sleep(until: start + .seconds(60 * (minute + 1)), clock: .continuous)
            }
            return samples
        }

        // Assert
        let lastHour = samples.suffix(max(samples.count / 2, 2))
        #expect(samples.count == minutes)
        #expect(samples.allSatisfy { Double($0.bytes) < 40 * megabyte })
        #expect(FootprintSample.slopePerHour(Array(lastHour)) < megabyte)
    }

    /// PN-S28 `agentStaysWithinBudgetsOverAMillionEventsAndTwoHundredHandovers`: nio sends a million events through
    /// its own `room_send` into 1,000 rooms; every 5,000 events the account goes to an app-role host and back, once (in
    /// the middle) with a 50 MB catch-up waiting for the agent (`SoakCatchUp`); then the agent idles for 10 minutes.
    /// The footprint, sampled after every batch, stays under 40 MB and the least-squares slope over the second half
    /// stays under 1 MB per 100,000 events (backbone 9.1); the agent's lease census logs no owner component that
    /// outlived its lease (weak references, checked at each safety pass); over the idle window the agent uses under 0.1%
    /// CPU and makes no request but its long polls, at most one held poll per 30 s period (PN 1.15; `IdleMeasurement`
    /// tells the polls tuwunel answers early apart).
    @Test func agentStaysWithinBudgetsOverAMillionEventsAndTwoHundredHandovers() async throws {
        // Arrange
        let plan = SoakPlan.full(events: SoakScale.events)
        let megabyte = 1_024.0 * 1_024.0

        // Act
        let run = try await BundledAgentScenario.with(keepAlive: true) { context in
            let capture = try await LeaseFaultCapture.start(folder: context.scenario.folder)
            let outcome: Result<BundledSoakRun, any Error>
            do {
                outcome = .success(try await Self.soak(plan, context: context))
            } catch {
                outcome = .failure(error)
            }
            let faults = capture.faults
            await capture.stop()
            return try outcome.get().with(faults: faults)
        }

        // Assert
        let secondHalf = run.samples.suffix(max(run.samples.count / 2, 2))
        #expect(run.samples.count == plan.handovers)
        #expect(run.samples.allSatisfy { Double($0.bytes) < 40 * megabyte })
        #expect(FootprintSample.slopePerHour(Array(secondHalf)) / 3_600 * 100_000 < megabyte)
        #expect(run.leaseFaults.isEmpty, "owner components outlived their lease: \(run.leaseFaults)")
        #expect(run.idle.cpuShare < 0.001, "idle CPU \(run.idle.cpu) over \(run.idle.window)")
        #expect(run.idle.others.isEmpty, "idle requests other than /sync long polls: \(run.idle.others)")
        #expect(run.idle.heldPolls <= run.idle.allowedHeldPolls, "held long polls: \(run.idle.heldPolls)")
        #expect(run.idle.earlyPolls <= run.idle.heldPolls + 1, "early long polls: \(run.idle.earlyPolls)")
    }

    /// PN-S28's schedule against the bundled agent of `context`: the batches, the handovers with the catch-up, the
    /// footprint samples (against the events sent, written as seconds) and the idle window.
    private static func soak(_ plan: SoakPlan, context: BundledAgentScenario) async throws -> BundledSoakRun {
        try await SoakTraffic.with(plan, scenario: context.scenario, user: context.account.user) { traffic in
            var samples: [FootprintSample] = []
            var sent = 0
            for handover in 0..<plan.handovers {
                _ = try await traffic.send(perRoom: plan.perRoomPerHandover, label: "batch \(handover)")
                sent += plan.perRoomPerHandover * plan.rooms
                try await context.waitUntilCaughtUp()
                let pid = try await context.root.waitForPhase(.running, build: context.bundle.build)
                samples.append(FootprintSample(at: .seconds(sent), bytes: try AgentFootprint.measure(pid).bytes))
                let app = try await context.scenario.launch(.app)
                _ = try await app.waitForOwning(context.account.key)
                if handover == plan.catchUpHandover {
                    try await SoakCatchUp.handBack(from: app, traffic: traffic, plan: plan, scenario: context.scenario)
                } else {
                    try await app.quit()
                }
                try await context.waitUntilOwning()
            }
            try await context.waitUntilCaughtUp()
            let pid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            let idle = try await IdleMeasurement.measure(pid, proxy: context.scenario.proxy, for: plan.idle)
            return BundledSoakRun(samples: samples, idle: idle, leaseFaults: [])
        }
    }
}

/// What PN-S28 measured of the bundled agent.
struct BundledSoakRun: Sendable {
    /// The footprint after each batch.
    let samples: [FootprintSample]
    /// The idle window at the end.
    let idle: IdleMeasurement
    /// The lease census's faults the agent logged during the run.
    let leaseFaults: [String]

    /// The run with `faults` as its census faults.
    func with(faults: [String]) -> BundledSoakRun {
        BundledSoakRun(samples: samples, idle: idle, leaseFaults: faults)
    }
}

/// The scale of the soaks: the full scale of PN 4.2 unless lowered for a trial run.
enum SoakScale {
    /// Minutes of the idle soak (120).
    static var minutes: Int {
        ProcessInfo.processInfo.environment["FABRIC_SOAK_MINUTES"].flatMap(Int.init) ?? 120
    }

    /// Events of the event soak (1,000,000).
    static var events: Int {
        ProcessInfo.processInfo.environment["FABRIC_SOAK_EVENTS"].flatMap(Int.init) ?? 1_000_000
    }
}

/// One footprint sample against a running measure (time, or for the event soak the events sent, written as seconds).
struct FootprintSample: Sendable {
    /// Where on the measure the sample was taken.
    let at: Duration
    /// The footprint in bytes.
    let bytes: Int64

    /// The least-squares slope of `samples` in bytes per hour of the measure.
    static func slopePerHour(_ samples: [FootprintSample]) -> Double {
        let points = samples.map { (Double($0.at.components.seconds) / 3_600, Double($0.bytes)) }
        let count = Double(points.count)
        let meanX = points.map(\.0).reduce(0, +) / count
        let meanY = points.map(\.1).reduce(0, +) / count
        let numerator = points.reduce(0) { $0 + ($1.0 - meanX) * ($1.1 - meanY) }
        let denominator = points.reduce(0) { $0 + ($1.0 - meanX) * ($1.0 - meanX) }
        return denominator > 0 ? numerator / denominator : 0
    }
}
