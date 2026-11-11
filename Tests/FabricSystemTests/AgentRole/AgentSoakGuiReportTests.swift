import FabricCore
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The soaks of the bundled agent role as release-report figures (PN-S28, PN-S28b; backbone 9.1; owner decision 18,
/// docs/TESTING.md rule 4): the shipped executable in its agent role, started by launchd, with the real
/// `UserNotificationPresenter`, `AgentRole`'s run loop and its autorelease pools, handing the account over to an
/// app-role host and back again and again, its footprint and CPU read from outside.
///
/// A report suite: the figures go to the release report (`ReportRun`) beside their BB 9.1 targets and never fail a run.
/// What gates the same rows is counted elsewhere: the resource census and idle-request tests of S-IDLE-RESIDUE (timers,
/// requests, rows and leases after simulated hours, nothing left of a lease after a handover) and the presenter's
/// weak-reference census of its callback objects (FabricPlatformTests). The run still fails when a handover does not
/// complete or an owner component outlives its lease. The bundled agent runs on the system clocks (the accelerated
/// suite timing is gone), so real time passes here and only here: only `scripts/test.sh report` with `gui --opt-in`
/// runs it, the owner at the Mac, for hours. The scale can be lowered for a trial run with `FABRIC_SOAK_MINUTES` and
/// `FABRIC_SOAK_EVENTS`.
@Suite(.scratchDirectory, .serialized, .enabled(if: GuiSuite.isOptedIn), .skippedUnderTheScreenRequest, .reportRun)
struct AgentSoakGuiReportTests {
    /// PN-S28b's idle soak as a report (it replaces `agentIdleSoakHasNoTimeDrivenGrowth`): the agent owns one account
    /// for two hours of real time with no events, handing it to an app-role host and back every two minutes; its
    /// footprint, sampled every minute, is reported against 40 MB, and the least-squares growth over the last hour is
    /// reported in bytes per hour. The bundled agent observes the Mac's real sleep, wake and path events, which a test
    /// cannot inject, so PN 4.2's sleep, wake and path changes are not part of this run.
    @Test func bundledAgentIdleFootprintOverTwoHoursReport() async throws {
        // Arrange
        let minutes = SoakScale.minutes

        // Act
        let samples = try await BundledAgentScenario.with(keepAlive: true) { context in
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
        try ReportRun.record(
            try ReportFigure(
                scenario: "agent.bundledIdleFootprint", unit: .bytes, samples: samples.map(\.bytes),
                target: FigureTarget(.p99, limit: 40 * 1_024 * 1_024)))
        try ReportRun.record(
            try ReportFigure(
                scenario: "agent.bundledIdleGrowthPerHour", unit: .bytes, samples: [Int64(FootprintSample.slopePerHour(Array(lastHour)))],
                target: FigureTarget(.median, limit: 1_024 * 1_024)))
    }

    /// PN-S28's bundled soak as a report (it replaces `agentStaysWithinBudgetsOverAMillionEventsAndTwoHundredHandovers`):
    /// nio sends a million events through its own `room_send` into 1,000 rooms; every 5,000 events the account goes to
    /// an app-role host and back, once (in the middle) with a 50 MB catch-up waiting for the agent (`SoakCatchUp`); then
    /// the agent idles for 10 minutes. Reported: the footprint after every batch (against 40 MB), the CPU share over
    /// the idle window (against 0.1%), and the idle window's held and early long polls and other requests (PN 1.15).
    /// Gating: every handover completes, and the agent's lease census logs no owner component that outlived its lease.
    @Test func bundledAgentFootprintAndIdleCpuOverAMillionEventsReport() async throws {
        // Arrange
        let plan = SoakPlan.full(events: SoakScale.events)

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
        #expect(run.samples.count == plan.handovers)
        #expect(run.leaseFaults.isEmpty, "owner components outlived their lease: \(run.leaseFaults)")
        try ReportRun.record(
            try ReportFigure(
                scenario: "agent.bundledSoakFootprint", unit: .bytes, samples: run.samples.map(\.bytes),
                target: FigureTarget(.p99, limit: 40 * 1_024 * 1_024)))
        try ReportRun.record(
            try ReportFigure(
                scenario: "agent.bundledIdleCpu", unit: .partsPerMillion, samples: [Int64(run.idle.cpuShare * 1_000_000)],
                target: FigureTarget(.median, limit: 1_000)))
        try ReportRun.record(
            try ReportFigure(
                scenario: "agent.bundledIdleHeldPolls", unit: .count, samples: [Int64(run.idle.heldPolls)],
                target: FigureTarget(.median, limit: Int64(run.idle.allowedHeldPolls))))
        try ReportRun.record(try ReportFigure(scenario: "agent.bundledIdleEarlyPolls", unit: .count, samples: [Int64(run.idle.earlyPolls)]))
        try ReportRun.record(try ReportFigure(scenario: "agent.bundledIdleOtherRequests", unit: .count, samples: [Int64(run.idle.others.count)]))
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
