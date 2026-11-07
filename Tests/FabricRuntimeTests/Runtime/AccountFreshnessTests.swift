import FabricAPI
import FabricCore
import FabricNet
import FabricRuntime
import FabricSync
import FabricTestTime
import Synchronization
import Testing

/// How one lease turns what it learns into the freshness every list and timeline shows (DC 6.3, ES 1.8.3, STARTUP-06;
/// CR-W13-164): the engine's own reports on a satisfied path, `offline` while the process has no path or the server
/// answers nothing, `offline` after the path returns until the server answers again, and each change reported once,
/// for the lease's account, to the environment's `FreshnessReporting`; the engine's observer (`SyncWatch`) feeds it.
struct AccountFreshnessTests {
    /// On a satisfied path with a reachable server the board shows what the engine reported, and nothing new before the
    /// engine's first report, so the board keeps the composition's seed from the store.
    @Test func engineReportsShowAsTheyAreOnASatisfiedPathWithAReachableServer() throws {
        // Arrange
        var facts = FreshnessFacts(path: .satisfied)
        let since = try CommitSeq(7)

        // Act
        let beforeAnyReport = facts.shown
        facts.engineReported(.catchingUp(since: since))
        let catchingUp = facts.shown
        facts.engineReported(.live)
        let live = facts.shown
        facts.engineReported(.neverLoaded)
        let neverLoaded = facts.shown

        // Assert
        #expect(beforeAnyReport == .nothingNew)
        #expect(catchingUp == .known(.catchingUp(since: since)))
        #expect(live == .known(.live))
        #expect(neverLoaded == .known(.neverLoaded))
    }

    /// No satisfied path is `offline` whatever the engine said last or says meanwhile (its request waits at the
    /// coordinator's gate without failing), from a lease that starts on no path as well.
    @Test func unsatisfiedPathShowsOfflineWhateverTheEngineReports() throws {
        // Arrange
        var facts = FreshnessFacts(path: .satisfied)
        facts.engineReported(.live)
        let startedOffline = FreshnessFacts(path: .unsatisfied)

        // Act
        facts.pathChanged(.unsatisfied)
        let afterLoss = facts.shown
        facts.engineReported(.catchingUp(since: try CommitSeq(3)))
        let engineMeanwhile = facts.shown
        facts.answerCommitted()
        let commitMeanwhile = facts.shown

        // Assert
        #expect(afterLoss == .known(.offline))
        #expect(engineMeanwhile == .known(.offline))
        #expect(commitMeanwhile == .known(.offline))
        #expect(startedOffline.shown == .known(.offline))
    }

    /// A path that returns is still `offline` until the server answers: a committed unit shows the engine's last report
    /// again, and so does news from the engine itself; a second satisfied report changes nothing.
    @Test func regainedPathStaysOfflineUntilTheServerAnswersOrTheEngineReports() throws {
        // Arrange
        var byCommit = FreshnessFacts(path: .satisfied)
        byCommit.engineReported(.live)
        byCommit.pathChanged(.unsatisfied)
        var byReport = byCommit
        let since = try CommitSeq(11)

        // Act
        byCommit.pathChanged(.satisfied)
        let regained = byCommit.shown
        byCommit.pathChanged(.satisfied)
        let regainedTwice = byCommit.shown
        byCommit.answerCommitted()
        let answered = byCommit.shown
        byReport.pathChanged(.satisfied)
        byReport.engineReported(.catchingUp(since: since))
        let reported = byReport.shown

        // Assert
        #expect(regained == .known(.offline))
        #expect(regainedTwice == .known(.offline))
        #expect(byCommit.path == .satisfied)
        #expect(answered == .known(.live))
        #expect(reported == .known(.catchingUp(since: since)))
    }

    /// An unreachable server (`serverUnreachable`, three attempts without an answer) is `offline` until the engine is
    /// healthy again; unreadable responses and a resource limit are answers, so the engine's report stays shown.
    @Test func unreachableServerShowsOfflineUntilTheEngineIsHealthyAgain() throws {
        // Arrange
        var facts = FreshnessFacts(path: .satisfied)
        facts.engineReported(.live)
        let limit = ResourceLimit(adminContact: nil, message: nil)

        // Act
        facts.healthChanged(.serverUnreachable)
        let unreachable = facts.shown
        facts.healthChanged(.healthy)
        let healthy = facts.shown
        facts.healthChanged(.unreadableResponses)
        let unreadable = facts.shown
        facts.healthChanged(.resourceLimited(limit))
        let limited = facts.shown

        // Assert
        #expect(unreachable == .known(.offline))
        #expect(healthy == .known(.live))
        #expect(unreadable == .known(.live))
        #expect(limited == .known(.live))
    }

    /// The reporter reports each change of what the facts show once, for its account, and nothing before the engine's
    /// first report: a repeated report, a second path loss and a commit that changes nothing stay silent.
    @Test func reporterSendsEachChangeOnceForItsAccount() throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let sink = FreshnessRecorder()
        let freshness = AccountFreshness(account: account, reporting: sink, path: .satisfied)

        // Act
        freshness.answerCommitted()
        freshness.engineReported(.live)
        freshness.engineReported(.live)
        freshness.pathChanged(.unsatisfied)
        freshness.pathChanged(.unsatisfied)
        freshness.pathChanged(.satisfied)
        freshness.answerCommitted()
        freshness.answerCommitted()

        // Assert
        #expect(sink.reports == [HeardFreshness(.live, account), HeardFreshness(.offline, account), HeardFreshness(.live, account)])
        #expect(freshness.shown == .known(.live))
    }

    /// The reporter follows the process's path from the work conditions, the path read when it starts included: a path
    /// lost before the follow began is `offline` at once, its return stays `offline`, and a committed answer ends it.
    @Test func followTakesThePathOfTheProcessConditions() async throws {
        // Arrange
        let time = ManualTimeSource()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let sink = FreshnessRecorder()
        let conditions = ProcessConditions()
        let freshness = AccountFreshness(account: account, reporting: sink, path: .satisfied)
        freshness.engineReported(.live)
        conditions.record(.path(.unsatisfied))

        // Act
        let following = time.activity.root("test.freshness") { await freshness.follow(conditions) }
        await time.settle()
        let whileLost = freshness.shown
        conditions.record(.path(.satisfied(PrimaryInterface(name: "en0"))))
        await time.settle()
        let regained = freshness.shown
        freshness.answerCommitted()
        following.cancel()
        await following.value

        // Assert
        #expect(whileLost == .known(.offline))
        #expect(regained == .known(.offline))
        #expect(sink.reports == [HeardFreshness(.live, account), HeardFreshness(.offline, account), HeardFreshness(.live, account)])
    }

    /// The sync engine's observer hands the lease its freshness, its health and its committed units: the engine's
    /// `live` is reported, an unreachable server turns it `offline` until the engine is healthy again, and after a lost
    /// and regained path a committed segment shows it `live` again.
    @Test func syncWatchFeedsTheEnginesFreshnessHealthAndCommitsToTheLease() throws {
        // Arrange
        let time = ManualTimeSource()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let sink = FreshnessRecorder()
        let freshness = AccountFreshness(account: account, reporting: sink, path: .satisfied)
        let watchdog = DeliveryWatchdog(account: account, board: HealthBoard(), time: time.timeSource)
        let watch = SyncWatch(watchdog: watchdog, liveness: LivenessReporter(loop: LoopName("sync")), freshness: freshness)

        // Act
        watch.freshness(.live)
        watch.health(.serverUnreachable)
        watch.health(.healthy)
        freshness.pathChanged(.unsatisfied)
        freshness.pathChanged(.satisfied)
        watch.progressed(.segmentCommitted(index: 0, transaction: .milliseconds(5)))

        // Assert
        let live = HeardFreshness(.live, account)
        let offline = HeardFreshness(.offline, account)
        #expect(sink.reports == [live, offline, live, offline, live])
    }

    /// The lease outlives its engine runs (OwnerLoops builds a new engine, observed through a new `SyncWatch`, for every
    /// run): a run that left the server unreachable shows `offline`, and the next run, which reports its health from
    /// scratch at its first committed unit (`SyncEngineRunHealthTests`), shows `catchingUp` and then `live` once its
    /// answer is applied, instead of keeping the earlier run's `offline` for the rest of the lease.
    @Test func laterRunsHealthyAnswerEndsTheOfflineAnEarlierRunsUnreachableServerLeft() throws {
        // Arrange
        let time = ManualTimeSource()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let since = try CommitSeq(7)
        let sink = FreshnessRecorder()
        let freshness = AccountFreshness(account: account, reporting: sink, path: .satisfied)
        let watchdog = DeliveryWatchdog(account: account, board: HealthBoard(), time: time.timeSource)
        let firstRun = SyncWatch(watchdog: watchdog, liveness: LivenessReporter(loop: LoopName("sync")), freshness: freshness)
        let secondRun = SyncWatch(watchdog: watchdog, liveness: LivenessReporter(loop: LoopName("sync")), freshness: freshness)
        firstRun.freshness(.catchingUp(since: since))
        firstRun.health(.serverUnreachable)

        // Act
        secondRun.freshness(.catchingUp(since: since))
        secondRun.progressed(.segmentCommitted(index: 0, transaction: .milliseconds(5)))
        secondRun.health(.healthy)
        secondRun.freshness(.live)

        // Assert
        let catchingUp = HeardFreshness(.catchingUp(since: since), account)
        #expect(sink.reports == [catchingUp, HeardFreshness(.offline, account), catchingUp, HeardFreshness(.live, account)])
        #expect(freshness.shown == .known(.live))
    }
}

/// One report a `FreshnessRecorder` heard.
struct HeardFreshness: Sendable, Equatable {
    /// The freshness.
    let freshness: StreamFreshness
    /// The account.
    let account: AccountKey

    /// `freshness` of `account`.
    init(_ freshness: StreamFreshness, _ account: AccountKey) {
        self.freshness = freshness
        self.account = account
    }
}

/// A `FreshnessReporting` that records every report in order.
final class FreshnessRecorder: FreshnessReporting {
    /// The reports so far.
    private let recorded = Mutex<[HeardFreshness]>([])

    /// Nothing heard yet.
    init() {}

    /// Records the report.
    func report(_ freshness: StreamFreshness, for account: AccountKey) {
        recorded.withLock { $0.append(HeardFreshness(freshness, account)) }
    }

    /// The reports, in order.
    var reports: [HeardFreshness] {
        recorded.withLock { $0 }
    }
}
