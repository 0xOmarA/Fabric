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
/// them when its answers are errors, `noPath` while the process has no path and, in the coordinator's order, from its
/// lost path until its next answer, `serverUnreachable` while the coordinator reaches no answer from the homeserver or
/// the engine backs off from fast connection failures, and each change reported once, for the lease's account, to the
/// environment's `FreshnessReporting`; the engine's observer (`SyncWatch`) and the lease's followers of the path and
/// the coordinator's connectivity feed it.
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
    /// reach or trouble, an `online` the coordinator still publishes included.
    @Test func unsatisfiedPathShowsNoPathWhateverTheEngineReports() throws {
        // Arrange
        var facts = FreshnessFacts(path: .satisfied)
        facts.engineReported(.live)
        facts.healthChanged(.serverTrouble)
        facts.connectivityChanged(.serverUnreachable)
        let startedOffline = FreshnessFacts(path: .unsatisfied)

        // Act
        facts.pathChanged(.unsatisfied)
        let afterLoss = facts.shown
        facts.engineReported(.catchingUp(since: try CommitSeq(3)))
        let engineMeanwhile = facts.shown
        facts.answerCommitted()
        facts.connectivityChanged(.online)
        let answerMeanwhile = facts.shown

        // Assert
        #expect(afterLoss == .known(.noPath))
        #expect(engineMeanwhile == .known(.noPath))
        #expect(answerMeanwhile == .known(.noPath))
        #expect(startedOffline.shown == .known(.noPath))
        #expect(StreamStanding.noPath.freshness == .offline)
    }

    /// The coordinator's lost path is `noPath` until it hears an answer: its `pathUnsatisfied`, and the `unknown` after
    /// it once the path returns (the reconnect), whatever the lease's own path says and whatever the engine reports,
    /// commits or says of its health meanwhile; its `online` then shows the engine's last report. An `unknown` with no
    /// lost path before it (a lease's start) says nothing either way, and a lease whose first value is `pathUnsatisfied`
    /// is offline until the homeserver answers, even when the coordinator never publishes the `unknown` of a homeserver
    /// it has not heard from yet.
    @Test func coordinatorsLostPathStaysOfflineUntilItHearsAnAnswer() throws {
        // Arrange
        var facts = FreshnessFacts(path: .satisfied)
        facts.engineReported(.live)
        facts.connectivityChanged(.online)
        var started = FreshnessFacts(path: .satisfied)
        started.engineReported(.live)
        var unheard = FreshnessFacts(path: .satisfied)
        unheard.engineReported(.neverLoaded)
        let since = try CommitSeq(11)

        // Act
        facts.connectivityChanged(.pathUnsatisfied)
        let lost = facts.shown
        facts.connectivityChanged(.unknown)
        let reconnecting = facts.shown
        facts.engineReported(.catchingUp(since: since))
        facts.answerCommitted()
        facts.healthChanged(.healthy)
        let engineMeanwhile = facts.shown
        facts.connectivityChanged(.online)
        let answered = facts.shown
        started.connectivityChanged(.unknown)
        unheard.connectivityChanged(.pathUnsatisfied)
        let unheardLost = unheard.shown
        unheard.connectivityChanged(.online)

        // Assert
        #expect(lost == .known(.noPath))
        #expect(reconnecting == .known(.noPath))
        #expect(engineMeanwhile == .known(.noPath))
        #expect(answered == .known(.answering(.catchingUp(since: since))))
        #expect(started.shown == .known(.answering(.live)))
        #expect(unheardLost == .known(.noPath))
        #expect(unheard.shown == .known(.answering(.neverLoaded)))
    }

    /// The lease's two followers deliver one path loss and return in either order (each follows its own stream): with
    /// the coordinator's `pathUnsatisfied`, `unknown` and `online` ahead of the path's own reports, or behind them, the
    /// stream ends answering once the coordinator heard an answer, and three error answers after it are server trouble,
    /// never offline. Before CR-W13-169's repair a returned path waited for news from the engine, which error answers
    /// never bring, so the board said "Offline" for the whole outage.
    @Test func eitherFollowerMayRunAheadAndTheAnswerAfterTheReconnectEndsTheOffline() {
        // Arrange
        var coordinatorAhead = FreshnessFacts(path: .satisfied)
        coordinatorAhead.engineReported(.live)
        coordinatorAhead.connectivityChanged(.online)
        var pathAhead = coordinatorAhead

        // Act
        coordinatorAhead.connectivityChanged(.pathUnsatisfied)
        coordinatorAhead.connectivityChanged(.unknown)
        coordinatorAhead.connectivityChanged(.online)
        coordinatorAhead.pathChanged(.unsatisfied)
        coordinatorAhead.pathChanged(.satisfied)
        let coordinatorAheadAnswered = coordinatorAhead.shown
        pathAhead.pathChanged(.unsatisfied)
        pathAhead.pathChanged(.satisfied)
        pathAhead.connectivityChanged(.pathUnsatisfied)
        pathAhead.connectivityChanged(.unknown)
        let pathAheadReconnecting = pathAhead.shown
        pathAhead.connectivityChanged(.online)
        let pathAheadAnswered = pathAhead.shown
        coordinatorAhead.healthChanged(.serverTrouble)
        pathAhead.healthChanged(.serverTrouble)

        // Assert
        #expect(coordinatorAheadAnswered == .known(.answering(.live)))
        #expect(pathAheadReconnecting == .known(.noPath))
        #expect(pathAheadAnswered == .known(.answering(.live)))
        #expect(coordinatorAhead.shown == .known(.serverTrouble(.live)))
        #expect(pathAhead.shown == .known(.serverTrouble(.live)))
    }

    /// A homeserver the coordinator finds unreachable while the path is up (ES 1.3.7: two connection-level failures in a
    /// row) is `serverUnreachable`, so lists and timelines read `offline`, whatever the engine reports or commits
    /// meanwhile and over its server trouble, until the coordinator hears from it again; then the engine's last report
    /// shows. An `unknown` after it (a path that went and came back) proves nothing either way.
    @Test func homeserverTheCoordinatorCannotReachIsOfflineUntilItAnswersAgain() throws {
        // Arrange
        var facts = FreshnessFacts(path: .satisfied)
        facts.engineReported(.live)
        var forgotten = facts
        let since = try CommitSeq(5)

        // Act
        facts.connectivityChanged(.serverUnreachable)
        let unreachable = facts.shown
        facts.engineReported(.catchingUp(since: since))
        facts.answerCommitted()
        facts.healthChanged(.serverTrouble)
        let engineMeanwhile = facts.shown
        facts.healthChanged(.healthy)
        facts.connectivityChanged(.online)
        let answered = facts.shown
        forgotten.connectivityChanged(.serverUnreachable)
        forgotten.connectivityChanged(.unknown)

        // Assert
        #expect(unreachable == .known(.serverUnreachable))
        #expect(StreamStanding.serverUnreachable.freshness == .offline)
        #expect(engineMeanwhile == .known(.serverUnreachable))
        #expect(answered == .known(.answering(.catchingUp(since: since))))
        #expect(forgotten.shown == .known(.answering(.live)))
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
    /// path is an unreachable homeserver, not an answering one, and the stream keeps the engine's report before it. Any
    /// sign of an answer ends it: the coordinator's `online` after another state, a health the engine reports (each
    /// follows an answer: three refusing ones are server trouble, never offline), a committed unit, or the engine's
    /// own next report. An `online` the coordinator held already says nothing new.
    @Test func enginesOwnOfflineIsAnUnreachableHomeserverUntilAnySignOfAnAnswer() throws {
        // Arrange
        var spinning = FreshnessFacts(path: .satisfied)
        spinning.engineReported(.live)
        spinning.connectivityChanged(.online)
        spinning.engineReported(.offline)
        var byCoordinator = spinning
        var byHealth = spinning
        var byCommit = spinning
        var byReport = spinning
        var byRepeatedOnline = spinning
        let since = try CommitSeq(9)

        // Act
        byCoordinator.connectivityChanged(.serverUnreachable)
        let unreachable = byCoordinator.shown
        byCoordinator.connectivityChanged(.online)
        byHealth.healthChanged(.serverTrouble)
        byCommit.answerCommitted()
        byReport.engineReported(.catchingUp(since: since))
        byRepeatedOnline.connectivityChanged(.online)

        // Assert
        #expect(spinning.shown == .known(.serverUnreachable))
        #expect(unreachable == .known(.serverUnreachable))
        #expect(byCoordinator.shown == .known(.answering(.live)))
        #expect(byHealth.shown == .known(.serverTrouble(.live)))
        #expect(byCommit.shown == .known(.answering(.live)))
        #expect(byReport.shown == .known(.answering(.catchingUp(since: since))))
        #expect(byRepeatedOnline.shown == .known(.serverUnreachable))
    }

    /// The reporter reports each change of what the facts show once, for its account, and nothing before the engine's
    /// first report: a repeated report, a second path loss and commits that change nothing stay silent.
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
    /// lost before the follow began is `noPath` at once, and its return alone shows the engine's report again (the
    /// reconnect is the coordinator's to show, and this lease follows none).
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
        let returned = freshness.shown
        following.cancel()
        await following.value

        // Assert
        #expect(whileLost == .known(.noPath))
        #expect(returned == .known(.answering(.live)))
        #expect(sink.reports == [HeardStanding(.answering(.live), account), HeardStanding(.noPath, account), HeardStanding(.answering(.live), account)])
    }

    /// The reporter follows the connectivity source of the account's homeserver: each value it hands over is read in
    /// order, so the coordinator's `serverUnreachable` is reported as an unreachable homeserver, an `unknown` after it
    /// as the engine's report again, its `pathUnsatisfied` as no path, the `unknown` of the path's return as no path
    /// still, and its `online` as the engine's report again.
    @Test func followTakesTheConnectivityOfTheHomeserver() async throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let homeserver = try HomeserverURL(validating: "https://home.invalid")
        let sink = FreshnessRecorder()
        let freshness = AccountFreshness(account: account, reporting: sink, path: .satisfied)
        freshness.engineReported(.live)
        let source = ScriptedConnectivity(
            of: homeserver, [.online, .serverUnreachable, .serverUnreachable, .unknown, .pathUnsatisfied, .unknown, .online])

        // Act
        await freshness.follow(source, of: homeserver)

        // Assert
        let live = HeardStanding(.answering(.live), account)
        let noPath = HeardStanding(.noPath, account)
        #expect(sink.reports == [live, HeardStanding(.serverUnreachable, account), live, noPath, live])
        #expect(source.followed == [homeserver])
    }

    /// The sync engine's observer hands the lease its freshness, its health and its committed units: the engine's
    /// `live` is reported, server trouble is reported beside it until the engine is healthy again, its own `offline` is
    /// an unreachable homeserver, and a committed segment after it shows it `live` again.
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
        watch.freshness(.offline)
        watch.progressed(.segmentCommitted(index: 0, transaction: .milliseconds(5)))

        // Assert
        let live = HeardStanding(.answering(.live), account)
        let unreachable = HeardStanding(.serverUnreachable, account)
        #expect(sink.reports == [live, HeardStanding(.serverTrouble(.live), account), live, unreachable, live])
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
