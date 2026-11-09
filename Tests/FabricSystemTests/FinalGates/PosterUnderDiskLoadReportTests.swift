import FabricCore
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// BB-A23 `echoAndPosterStayFastUnderParallelDiskLoad`, the poster's leg (backbone 9.1, PN 1.15, C76, attack R1-P7;
/// PLAN W13.2): under attack X2's parallel writers a power-safe commit takes p95 92 ms on this machine, and the poster's
/// record commit may take that long, which delays only the record, never the adds. A report suite (owner decision 18,
/// docs/TESTING.md rule 4): its times go into the release report and never fail a run. What gates the clause is
/// counted in the normal suites: a pass's record commit, held at a gate, holds back no later pass's adds
/// (`ReconcilerWorkTests/nextPassAddsWhileTheRecordCommitOfThePassBeforeIsHeld`), and each pass of 20 adds records
/// them in one transaction (`ReconcilerWorkTests/passesAfterTwentyNewMessagesEachAddThemAndRecordInOneTransaction`).
///
/// The figure comes from a real process, since a test process's stores run on the test VFS, whose syncs never reach the
/// disk: an agent-role `FabricHost` of a `SystemScenario` (real clocks, the plain unix VFS, its notifications in the
/// root's shared center) owns an account that a nio peer sends rounds of 20 messages to in one room, while the three
/// `dd` writers of `ParallelDiskLoad` load the disk. Each round is timed from the peer's sends being accepted to the
/// center holding all twenty of the round's notifications, posted by the agent: the sync's own power-safe commit, the
/// 50 ms coalescing and the adds, but no record commit, which follows the adds. Weaker than PN 1.15's row and said so:
/// the time includes the long poll's delivery and the sync's commit, not the pass alone.
///
/// The test still fails when a round's notifications never arrive or the load completed no pass. Only
/// `scripts/test.sh report` runs it (`.reportRun`); it needs no bundled app and places no keychain item.
@Suite(.serialized, .scratchDirectory, .reportRun)
struct PosterUnderDiskLoadReportTests {
    /// Rounds of twenty messages timed.
    static let rounds = 10
    /// Messages per round: PN 1.15's pass of 20 adds.
    static let perRound = 20

    /// Ten rounds of twenty messages to an agent-owned account under the parallel writers, each from the peer's sends to
    /// the twentieth notification posted.
    @Test func posterAddsStayFastUnderParallelDiskLoad() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "x2-poster-load")

        // Act
        let run = try await SystemScenario.with { scenario in
            try await PosterUnderDiskLoad.run(rounds: Self.rounds, perRound: Self.perRound, scenario: scenario, loadIn: folder)
        }

        // Assert
        #expect(run.rounds.count == Self.rounds)
        #expect(run.passes > 0, "the disk load completed no pass, so the poster was measured without it")
        try ReportRun.record(try ReportFigure(scenario: "notify.posterAdds.diskLoad", durations: run.rounds))
        try ReportRun.record(try ReportFigure(scenario: "notify.posterAdds.diskLoad.passes", unit: .count, samples: [Int64(run.passes)]))
    }
}

/// The poster's rounds under the load.
enum PosterUnderDiskLoad {
    /// How long one round's notifications may take before the run fails: the report runs outside the runner's
    /// watchdog, so every wait carries a deadline.
    static let roundLimit = Duration.seconds(120)

    /// Signs an account in through an agent-role host, has a nio peer create a room with it, starts the load in
    /// `folder`, and times `rounds` rounds of `perRound` messages.
    static func run(rounds: Int, perRound: Int, scenario: SystemScenario, loadIn folder: URL) async throws -> PosterUnderDiskLoadRun {
        let agent = try await scenario.launch(.agent)
        let account = try await scenario.signIn("poster", through: agent)
        _ = try await agent.waitForOwning(account.key)
        let plan = SoakPlan(events: rounds * perRound, rooms: 1, handovers: 0, catchUpStateEvents: 0, idle: .zero)
        return try await SoakTraffic.with(plan, scenario: scenario, user: account.user) { traffic in
            let center = CenterRecords(file: scenario.center)
            let load = try ParallelDiskLoad.start(in: folder)
            var samples: [Duration] = []
            do {
                for round in 0..<rounds {
                    let label = "x2 round \(round) room 0 message "
                    _ = try await traffic.send(perRoom: perRound, label: "x2 round \(round)")
                    let sent = ContinuousClock.now
                    try await within("round \(round)'s notifications are posted", roundLimit) {
                        try await agent.readAfterEachPass {
                            Set(try center.eventAdds(containing: label).map(\.request.identifier)).count >= perRound ? () : nil
                        }
                    }
                    samples.append(sent.duration(to: ContinuousClock.now))
                }
            } catch {
                load.stop()
                throw error
            }
            return PosterUnderDiskLoadRun(rounds: samples, passes: load.stop())
        }
    }

    /// Runs `wait`, failing with `HarnessFailure.timedOut` naming `what` once `limit` has passed on the continuous clock,
    /// whether or not `wait` has ended (this report's own bound, which no gating test uses). `wait` runs in a task of its
    /// own, cancelled and left to end on its own at the deadline.
    private static func within(_ what: String, _ limit: Duration, _ wait: @escaping @Sendable () async throws -> Void) async throws {
        let (settlements, settle) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingOldest(1))
        let failure = Mutex<(any Error)?>(nil)
        let work = Task {
            do {
                try await wait()
            } catch {
                failure.withLock { $0 = error }
            }
            settle.yield(true)
        }
        let timer = Task {
            guard (try? await ContinuousClock().sleep(for: limit)) != nil else {
                return
            }
            settle.yield(false)
        }
        defer {
            work.cancel()
            timer.cancel()
            settle.finish()
        }
        var next = settlements.makeAsyncIterator()
        guard await next.next() == true else {
            throw HarnessFailure.timedOut(what: what)
        }
        if let error = failure.withLock({ $0 }) {
            throw error
        }
    }
}

/// What the poster's rounds measured.
struct PosterUnderDiskLoadRun: Sendable {
    /// Each round's time from the sends to its last notification.
    let rounds: [Duration]
    /// The load's completed passes.
    let passes: Int
}
