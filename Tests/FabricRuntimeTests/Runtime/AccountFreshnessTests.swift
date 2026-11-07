import FabricAPI
import FabricCore
import FabricNet
import FabricRuntime
import FabricSync
import FabricTestTime
import Synchronization
import Testing

/// How one lease turns what it learns into the standing every list, timeline and footer shows (DC 6.3, ES 1.3.7, 1.8.3,
/// STARTUP-06; CR-W13-164, CR-W13-169): the engine's own reports while the homeserver answers, server trouble beside
/// them when its answers are errors, `noPath` while the process has no path and after it returns until the server
/// answers again, `serverUnreachable` while the coordinator reaches no answer from the homeserver, and each change
/// reported once, for the lease's account, to the environment's `FreshnessReporting`; the engine's observer
/// (`SyncWatch`) and the lease's followers of the path and the coordinator's connectivity feed it.
struct AccountFreshnessTests {
    /// On a satisfied path with a reachable homeserver the board shows what the engine reported, and nothing new before
    /// the engine's first report, so the board keeps the composition's seed from the store.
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
        #expect(catchingUp == .known(.answering(.catchingUp(since: since))))
        #expect(live == .known(.answering(.live)))
        #expect(neverLoaded == .known(.answering(.neverLoaded)))
    }

    /// No satisfied path is `noPath` whatever the engine said last or says meanwhile (its request waits at the
    /// coordinator's gate without failing), from a lease that starts on no path as well, and whatever the homeserver's
    /// reach or trouble.
    @Test func unsatisfiedPathShowsNoPathWhateverTheEngineReports() throws {
        // Arrange
        var facts = FreshnessFacts(path: .satisfied)
        facts.engineReported(.live)
        facts.healthChanged(.serverTrouble)
        facts.reachChanged(.unreachable)
        let startedOffline = FreshnessFacts(path: .unsatisfied)

        // Act
        facts.pathChanged(.unsatisfied)
        let afterLoss = facts.shown
        facts.engineReported(.catchingUp(since: try CommitSeq(3)))
        let engineMeanwhile = facts.shown
        facts.answerCommitted()
        let commitMeanwhile = facts.shown

        // Assert
        #expect(afterLoss == .known(.noPath))
        #expect(engineMeanwhile == .known(.noPath))
        #expect(commitMeanwhile == .known(.noPath))
        #expect(startedOffline.shown == .known(.noPath))
        #expect(StreamStanding.noPath.freshness == .offline)
    }

    /// A path that returns is still `noPath` until the server answers: a committed unit shows the engine's last report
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
        #expect(regained == .known(.noPath))
        #expect(regainedTwice == .known(.noPath))
        #expect(byCommit.path == .satisfied)
        #expect(answered == .known(.answering(.live)))
        #expect(reported == .known(.answering(.catchingUp(since: since))))
    }

    /// A homeserver the coordinator finds unreachable while the path is up (ES 1.3.7: two connection-level failures in a
    /// row) is `serverUnreachable`, so lists and timelines read `offline`, whatever the engine reports or commits
    /// meanwhile and over its server trouble, until the coordinator hears from it again; then the engine's last report
    /// shows. Only the coordinator's `serverUnreachable` is unreachable: `online`, `unknown` and `pathUnsatisfied` (which
    /// the path itself shows) are not.
    @Test func homeserverTheCoordinatorCannotReachIsOfflineUntilItAnswersAgain() throws {
        // Arrange
        var facts = FreshnessFacts(path: .satisfied)
        facts.engineReported(.live)
        let since = try CommitSeq(5)

        // Act
        facts.reachChanged(ServerReach(.serverUnreachable))
        let unreachable = facts.shown
        facts.engineReported(.catchingUp(since: since))
        facts.answerCommitted()
        facts.healthChanged(.serverTrouble)
        let engineMeanwhile = facts.shown
        facts.healthChanged(.healthy)
        facts.reachChanged(ServerReach(.online))
        let answered = facts.shown

        // Assert
        #expect(unreachable == .known(.serverUnreachable))
        #expect(StreamStanding.serverUnreachable.freshness == .offline)
        #expect(engineMeanwhile == .known(.serverUnreachable))
        #expect(answered == .known(.answering(.catchingUp(since: since))))
        #expect([ServerReach(.online), ServerReach(.unknown), ServerReach(.pathUnsatisfied)] == [.reachable, .reachable, .reachable])
    }

    /// Server trouble (`serverTrouble`: three `/sync` answers in a row were 5xx, rate limits or a proxy's refusal) is
    /// never offline: the board shows the engine's last report with the trouble beside it until the engine is healthy
    /// again. Unreadable responses and a resource limit are the health surfaces' (ES 1.8.11), not trouble.
    @Test func serverTroubleKeepsTheEnginesFreshnessAndIsNeverOffline() throws {
        // Arrange
        var facts = FreshnessFacts(path: .satisfied)
        facts.engineReported(.live)
        let limit = ResourceLimit(adminContact: nil, message: nil)

        // Act
        facts.healthChanged(.serverTrouble)
        let trouble = facts.shown
        facts.healthChanged(.healthy)
        let healthy = facts.shown
        facts.healthChanged(.unreadableResponses)
        let unreadable = facts.shown
        facts.healthChanged(.resourceLimited(limit))
        let limited = facts.shown

        // Assert
        #expect(trouble == .known(.serverTrouble(.live)))
        #expect(StreamStanding.serverTrouble(.live).freshness == .live)
        #expect(healthy == .known(.answering(.live)))
        #expect(unreadable == .known(.answering(.live)))
        #expect(limited == .known(.answering(.live)))
    }

    /// The engine's own `offline` (it backs off from connection failures that return within a second) on a satisfied
    /// path is an unreachable homeserver, not an answering one: a missing path holds requests at the gate instead.
    @Test func enginesOwnOfflineOnASatisfiedPathIsAnUnreachableHomeserver() {
        // Arrange
        var facts = FreshnessFacts(path: .satisfied)
        facts.engineReported(.live)

        // Act
        facts.engineReported(.offline)
        let spinning = facts.shown
        facts.engineReported(.live)
        let answered = facts.shown

        // Assert
        #expect(spinning == .known(.serverUnreachable))
        #expect(answered == .known(.answering(.live)))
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
        #expect(sink.reports == [HeardStanding(.answering(.live), account), HeardStanding(.noPath, account), HeardStanding(.answering(.live), account)])
        #expect(freshness.shown == .known(.answering(.live)))
    }

    /// The reporter follows the process's path from the work conditions, the path read when it starts included: a path
    /// lost before the follow began is `noPath` at once, its return stays `noPath`, and a committed answer ends it.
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
        #expect(whileLost == .known(.noPath))
        #expect(regained == .known(.noPath))
        #expect(sink.reports == [HeardStanding(.answering(.live), account), HeardStanding(.noPath, account), HeardStanding(.answering(.live), account)])
    }

    /// The reporter follows the connectivity source of the account's homeserver: each value it hands over is the reach,
    /// so the coordinator's `serverUnreachable` is reported as an unreachable homeserver and its `online` as the
    /// engine's report again.
    @Test func followTakesTheConnectivityOfTheHomeserver() async throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let homeserver = try HomeserverURL(validating: "https://home.invalid")
        let sink = FreshnessRecorder()
        let freshness = AccountFreshness(account: account, reporting: sink, path: .satisfied)
        freshness.engineReported(.live)
        let source = ScriptedConnectivity(of: homeserver, [.online, .serverUnreachable, .serverUnreachable, .unknown])

        // Act
        await freshness.follow(source, of: homeserver)

        // Assert
        let live = HeardStanding(.answering(.live), account)
        #expect(sink.reports == [live, HeardStanding(.serverUnreachable, account), live])
        #expect(source.followed == [homeserver])
    }

    /// The sync engine's observer hands the lease its freshness, its health and its committed units: the engine's
    /// `live` is reported, server trouble is reported beside it until the engine is healthy again, and after a lost and
    /// regained path a committed segment shows it `live` again.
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
        watch.health(.serverTrouble)
        watch.health(.healthy)
        freshness.pathChanged(.unsatisfied)
        freshness.pathChanged(.satisfied)
        watch.progressed(.segmentCommitted(index: 0, transaction: .milliseconds(5)))

        // Assert
        let live = HeardStanding(.answering(.live), account)
        let noPath = HeardStanding(.noPath, account)
        #expect(sink.reports == [live, HeardStanding(.serverTrouble(.live), account), live, noPath, live])
    }

    /// The lease outlives its engine runs (OwnerLoops builds a new engine, observed through a new `SyncWatch`, for every
    /// run): a run that left the server in trouble shows it, and the next run, which reports its health from scratch
    /// once its first answer is read (`SyncEngineRunHealthTests`), shows `catchingUp` and then `live` once its answer
    /// is applied, instead of keeping the earlier run's trouble for the rest of the lease.
    @Test func laterRunsHealthyAnswerEndsTheTroubleAnEarlierRunLeft() throws {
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
        firstRun.health(.serverTrouble)

        // Act
        secondRun.freshness(.catchingUp(since: since))
        secondRun.health(.healthy)
        secondRun.progressed(.segmentCommitted(index: 0, transaction: .milliseconds(5)))
        secondRun.freshness(.live)

        // Assert
        let catchingUp = HeardStanding(.answering(.catchingUp(since: since)), account)
        #expect(sink.reports == [catchingUp, HeardStanding(.serverTrouble(.catchingUp(since: since)), account), catchingUp, HeardStanding(.answering(.live), account)])
        #expect(freshness.shown == .known(.answering(.live)))
    }
}

/// One report a `FreshnessRecorder` heard.
struct HeardStanding: Sendable, Equatable {
    /// The standing.
    let standing: StreamStanding
    /// The account.
    let account: AccountKey

    /// `standing` of `account`.
    init(_ standing: StreamStanding, _ account: AccountKey) {
        self.standing = standing
        self.account = account
    }
}

/// A `FreshnessReporting` that records every report in order.
final class FreshnessRecorder: FreshnessReporting {
    /// The reports so far.
    private let recorded = Mutex<[HeardStanding]>([])

    /// Nothing heard yet.
    init() {}

    /// Records the report.
    func report(_ standing: StreamStanding, for account: AccountKey) {
        recorded.withLock { $0.append(HeardStanding(standing, account)) }
    }

    /// The reports, in order.
    var reports: [HeardStanding] {
        recorded.withLock { $0 }
    }
}

/// A `ConnectivitySource` that hands one homeserver's scripted values over in order and returns, recording which
/// homeserver it was asked to follow.
final class ScriptedConnectivity: ConnectivitySource {
    /// The homeserver the values are of.
    private let homeserver: HomeserverURL
    /// The values.
    private let values: [Connectivity]
    /// The homeservers followed so far.
    private let asked = Mutex<[HomeserverURL]>([])

    /// A source handing `values` of `homeserver` over.
    init(of homeserver: HomeserverURL, _ values: [Connectivity]) {
        self.homeserver = homeserver
        self.values = values
    }

    /// Hands the values over when `followed` is the scripted homeserver, nothing otherwise.
    func follow(_ followed: HomeserverURL, _ receive: @Sendable (Connectivity) -> Void) async {
        asked.withLock { $0.append(followed) }
        guard followed == homeserver else {
            return
        }
        for value in values {
            receive(value)
        }
    }

    /// The homeservers followed so far.
    var followed: [HomeserverURL] {
        asked.withLock { $0 }
    }
}
