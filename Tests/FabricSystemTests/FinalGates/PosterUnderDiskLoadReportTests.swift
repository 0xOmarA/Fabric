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
/// PLAN W13.2): under attack X2's parallel writers a power-safe commit takes p95 92 ms on this machine (F4). The poster's
/// record makes no sync of its own (`CommitFlush.deferred`), so the only power-safe commit before a notification's add
/// is the sync's own commit of the batch that decided it, and no record holds the owner's writer through a sync while a
/// later batch waits to commit. A report suite (owner decision 18, docs/TESTING.md rule 4): its times go into the
/// release report and never fail a run. What gates the clause is counted in the normal suites: a pass's record syncs
/// nothing while the batch that decided its adds syncs the log once in full
/// (`ReconcilerWorkTests/eachPassRecordsWithoutASyncWhileTheBatchThatDecidedItsAddsSyncsTheLog`, read from the test
/// VFS's sync ledger inside the writer), and each pass of 20 adds records them in one transaction
/// (`ReconcilerWorkTests/passesAfterTwentyNewMessagesEachAddThemAndRecordInOneTransaction`).
///
/// The figure comes from a real process, since a test process's stores run on the test VFS, whose syncs never reach the
/// disk: an agent-role `FabricHost` of a `SystemScenario` (real clocks, the plain unix VFS, its notifications in the
/// root's shared center) owns an account that a nio peer sends rounds of 20 messages to in one room, while the three
/// `dd` writers of `ParallelDiskLoad` load the disk. Each round is timed from the peer's sends being accepted to the
/// root's notification-center journal holding the round's twentieth add, read when the journal's file reports the
/// append (`CenterJournalWatch`), never at the end of the pass, whose record commit follows its adds. The next round is
/// sent at once, so its batch reaches the agent while the previous round's record may still be committing: a record
/// that synced the log would hold that batch's commit, and the round, for its sync. The time is weaker than PN 1.15's
/// row and says so: it includes the peer's sends, the long poll's delivery, the batch's own power-safe commit and the
/// 50 ms coalescing, not the pass alone.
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
    /// the twentieth notification added.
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

    /// Watches the root's notification-center journal, signs an account in through an agent-role host, has a nio peer
    /// create a room with it, starts the load in `folder`, and times `rounds` rounds of `perRound` messages, each to its
    /// twentieth add.
    static func run(rounds: Int, perRound: Int, scenario: SystemScenario, loadIn folder: URL) async throws -> PosterUnderDiskLoadRun {
        let watch = try CenterJournalWatch.watching(scenario.center, limit: roundLimit)
        defer { watch.cancel() }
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
                    let posted = try await watch.firstAppend("round \(round)'s notifications are posted") {
                        Set(try center.eventAdds(containing: label).map(\.request.identifier)).count >= perRound ? ContinuousClock.now : nil
                    }
                    samples.append(sent.duration(to: posted))
                }
            } catch {
                load.stop()
                throw error
            }
            return PosterUnderDiskLoadRun(rounds: samples, passes: load.stop())
        }
    }
}

/// Wakes on every write to the root's notification-center journal (a file-system source on the file), so a wait reads
/// the center at the append that made an add, whatever the poster does after it. The journal is created empty before
/// any host runs (the center appends to an existing file and creates it only when absent), so the source watches the
/// file the hosts append to.
///
/// ```swift
/// let watch = try CenterJournalWatch.watching(scenario.center, limit: .seconds(120))
/// defer { watch.cancel() }
/// let at = try await watch.firstAppend("the add") { try center.adds().count >= 20 ? ContinuousClock.now : nil }
/// ```
final class CenterJournalWatch: Sendable {
    /// The wakes: an append, or a wait's deadline.
    private let wakes: AsyncStream<JournalWake>
    /// Where the source and the deadlines yield.
    private let continuation: AsyncStream<JournalWake>.Continuation
    /// The file-system source on the journal.
    private let source: any DispatchSourceFileSystemObject
    /// How long one wait may take.
    private let limit: Duration
    /// The waits begun so far, which name their deadlines.
    private let waits = Mutex(0)

    /// Wakes from their parts.
    private init(
        wakes: AsyncStream<JournalWake>, continuation: AsyncStream<JournalWake>.Continuation, source: any DispatchSourceFileSystemObject,
        limit: Duration
    ) {
        self.wakes = wakes
        self.continuation = continuation
        self.source = source
        self.limit = limit
    }

    /// Creates `journal` empty when no host has written it yet, and watches it; each wait fails after `limit`.
    static func watching(_ journal: URL, limit: Duration) throws -> CenterJournalWatch {
        do {
            try Data().write(to: journal, options: .withoutOverwriting)
        } catch CocoaError.fileWriteFileExists {
            // A host created it first: watch that one.
        }
        let handle = try FileHandle(forReadingFrom: journal)
        let (wakes, continuation) = AsyncStream.makeStream(of: JournalWake.self, bufferingPolicy: .unbounded)
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: handle.fileDescriptor, eventMask: [.write, .extend], queue: DispatchQueue(label: "fabric.tests.center-journal"))
        source.setEventHandler { continuation.yield(.appended) }
        source.setCancelHandler { try? handle.close() }
        source.resume()
        return CenterJournalWatch(wakes: wakes, continuation: continuation, source: source, limit: limit)
    }

    /// The first value `read` returns, read now and again at each append to the journal; fails with
    /// `HarnessFailure.timedOut` naming `what` once `limit` has passed on the continuous clock (this report's own bound,
    /// which no gating test uses). One wait at a time.
    func firstAppend<Value>(_ what: String, _ read: () throws -> Value?) async throws -> Value {
        let wait = waits.withLock { count in
            count += 1
            return count
        }
        let continuation = continuation
        let limit = limit
        let deadline = Task {
            guard (try? await ContinuousClock().sleep(for: limit)) != nil else {
                return
            }
            continuation.yield(.deadline(wait))
        }
        defer { deadline.cancel() }
        if let value = try read() {
            return value
        }
        for await wake in wakes {
            switch wake {
            case .appended:
                if let value = try read() {
                    return value
                }
            case .deadline(let ended) where ended == wait:
                throw HarnessFailure.timedOut(what: what)
            case .deadline:
                continue
            }
        }
        throw HarnessFailure.timedOut(what: what)
    }

    /// Stops the source and ends the wakes.
    func cancel() {
        source.cancel()
        continuation.finish()
    }
}

/// What woke a journal wait.
private enum JournalWake: Sendable {
    /// The journal was written.
    case appended
    /// The deadline of the wait with this number passed.
    case deadline(Int)
}

/// What the poster's rounds measured.
struct PosterUnderDiskLoadRun: Sendable {
    /// Each round's time from the sends to its twentieth add.
    let rounds: [Duration]
    /// The load's completed passes.
    let passes: Int
}
