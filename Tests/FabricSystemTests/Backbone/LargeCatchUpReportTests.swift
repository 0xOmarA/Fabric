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
/// handover is timed from the app host's launch (process start included) to its `owning` event. The hosts run on an
/// `OwnedServerProcessRig` (manual clocks, one timeline; the prebuilt database is a server of the rig's own, since the
/// farm shares no prebuilt accounts), so the times are the real cost of the work with no timer of the hosts in them.
/// The run still fails when the agent never catches up (its long poll never takes the fresh message) or a handover
/// never completes. Only `scripts/test.sh report` runs it (`.reportRun`).
@Suite(.serialized, .scratchDirectory, .reportRun)
struct LargeCatchUpReportTests {
    /// Handovers timed.
    private static let handovers = 20

    /// The agent provisions the large account and catches up (the rig settles); a fresh message the peer then sends
    /// answers its parked long poll, and the rig settles with the answer consumed. Whether the message is placed is not
    /// asked: an agent never runs the bootstrap plan (DC 6.5), so a room the skeleton left without a snapshot places
    /// nothing until an app owns. The agent's lifetime maximum footprint is read (target 40 MB). Then
    /// twenty times an app host launches while the agent owns and idles, and the time to the app's `owning` is taken
    /// (target p95 300 ms), the app quitting and the agent owning again in between. The settle that relays the app's
    /// yield request runs beside the wait for `owning`, so the time ends at the event, not at the app's later work.
    @Test
    func largeCatchUpFootprintAndHandoverReport() async throws {
        // Arrange
        let large = try await LargeAccount.prepare(suite: "system")

        // Act
        let run = try await OwnedServerProcessRig.with(variant: large.variant) { rig in
            try await LargeCatchUpReportRun.run(large.manifest, on: rig, handovers: Self.handovers)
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
    /// Runs the catch-up of `manifest`'s account on `rig`, then `handovers` app launches.
    static func run(_ manifest: LargeAccountManifest, on rig: OwnedServerProcessRig, handovers: Int) async throws -> LargeCatchUpReport {
        let agent = try await rig.launch(.agent)
        let account = try await rig.signIn(manifest.main, through: agent)
        var agentGeneration = try await agent.waitForOwning(account.key)
        try await rig.settle()
        let poll = try await agent.parkedPoll()
        _ = try await rig.send("m.room.message", ["msgtype": "m.text", "body": "caught up"], to: manifest.directRooms[0], as: manifest.peer)
        try await agent.waitForAnswer(to: poll)
        try await rig.settle()
        let peak = try await agent.system.footprintReading().lifetimeMaximum
        var samples: [Duration] = []
        for _ in 0..<handovers {
            let start = ContinuousClock.now
            let app = try await rig.launch(.app)
            async let settled: Void = rig.settle()
            let appGeneration = try await app.waitForOwning(account.key, after: agentGeneration)
            samples.append(start.duration(to: ContinuousClock.now))
            try await settled
            try await app.quit()
            agentGeneration = try await agent.waitForOwning(account.key, after: appGeneration)
            try await rig.settle()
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

extension SystemHost {
    /// The host's whole `footprint` line: its footprint now, its lifetime maximum and its live malloc heap. Report
    /// support only (docs/TESTING.md rules 3 and 4): the report suites read it (this one and `AgentSoakReportTests`),
    /// and no gating test may, which lint L20 enforces by allowing it only in `*ReportTests` files.
    func footprintReading() async throws -> HostFootprintReading {
        let line = try await command("footprint")
        return HostFootprintReading(
            bytes: try line.decode(Int64.self, at: "bytes"), lifetimeMaximum: try line.decode(Int64.self, at: "lifetimeMaximum"),
            heapInUse: try line.decode(Int64.self, at: "heapInUse"))
    }
}

/// One answer of a host's `footprint` line (PN 4.3), in bytes: a report figure, never a gate.
struct HostFootprintReading: Sendable, Equatable {
    /// The host's `phys_footprint` when it answered.
    let bytes: Int64
    /// The largest `phys_footprint` of the host since it started.
    let lifetimeMaximum: Int64
    /// The bytes the host's malloc zones held in live allocations when it answered (CR-W13-14).
    let heapInUse: Int64
}
