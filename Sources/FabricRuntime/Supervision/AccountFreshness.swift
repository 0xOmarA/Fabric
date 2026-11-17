package import FabricAPI
package import FabricCore
package import FabricNet
package import FabricSync
internal import FabricWork
internal import Synchronization

/// Where each account's stream standing goes (ES 1.8.3; DC 6.3, STARTUP-06): the app's `FreshnessBoard`, which every
/// list, timeline and footer reads. The agent and the test host draw no window, so their roots hear nothing
/// (`NoFreshnessReporting`).
package protocol FreshnessReporting: Sendable {
    /// `account`'s stream now stands as `standing`.
    func report(_ standing: StreamStanding, for account: AccountKey)
    /// `account`'s room snapshots now stand as `bootstrap` (DC 6.5): the footer says when the server is too slow to send
    /// them.
    func report(_ bootstrap: SnapshotStanding, for account: AccountKey)
}

/// Reporters that draw no footer ignore the snapshots' standing.
extension FreshnessReporting {
    /// Discards the report.
    package func report(_ bootstrap: SnapshotStanding, for account: AccountKey) {}
}

/// Nobody hears freshness: the roots that draw no list or timeline (the agent, the test host) and runtime tests of
/// other parts.
package struct NoFreshnessReporting: FreshnessReporting {
    /// The value.
    package init() {}

    /// Discards the report.
    package func report(_ standing: StreamStanding, for account: AccountKey) {}
}

/// What one account's lists, timelines and footer show about its stream (ES 1.3.7, 1.8.3; DC 6.3; DESIGN 3.20.2,
/// surface map 21; CR-W13-169): whether the shown data is current, and when it may not be, why. The two offline cases
/// are the footer's two lines, and server trouble is W14.4's grey triangle, never offline: any HTTP answer proves the
/// homeserver reachable. Only those two cases read `offline`: the payload of the answering cases has no offline value.
package enum StreamStanding: Sendable, Equatable {
    /// The homeserver answers, or nothing says otherwise, and the stream is this.
    case answering(ReachableFreshness)
    /// The homeserver answers with errors (`SyncHealth.serverTrouble`: three `/sync` attempts in a row met a 5xx, a rate
    /// limit or a 4xx with no narrower meaning), and the stream is what the engine last reported: its stored position
    /// is the last answer the server gave that could be applied.
    case serverTrouble(ReachableFreshness)
    /// No answer from the homeserver while the path is up (the coordinator's `serverUnreachable`, ES 1.3.7: two
    /// connection-level failures in a row, or the engine backing off from failures that return at once), until the
    /// next answer: "Can't reach example.org · Fabric will keep trying".
    case serverUnreachable
    /// No satisfied path, or it returned and no answer arrived since: "Offline · Fabric will reconnect".
    case noPath

    /// The freshness every list and timeline renders: `offline` for both offline cases.
    package var freshness: StreamFreshness {
        switch self {
        case .answering(let stream), .serverTrouble(let stream): stream.freshness
        case .serverUnreachable, .noPath: .offline
        }
    }
}

/// How current the stream of a homeserver that answers is (DC 6.3; CR-W13-169): every `StreamFreshness` but `offline`,
/// which only a standing's two offline cases say, so an answering or troubled standing cannot claim it.
package enum ReachableFreshness: Sendable, Equatable {
    /// A response was applied in full, so the stored position is the server's latest answer (`StreamFreshness.live`).
    case live
    /// Not yet current, since this commit (`StreamFreshness.catchingUp`).
    case catchingUp(since: CommitSeq)
    /// No batch has ever been committed for the account (`StreamFreshness.neverLoaded`).
    case neverLoaded

    /// What `stored` alone shows (`StoredStream.freshness`): `neverLoaded`, or `catchingUp` since the commit it was read
    /// at. The app composition seeds the board with it before the first frame, so a store never claims `live`.
    package init(_ stored: StoredStream) {
        switch stored {
        case .neverLoaded: self = .neverLoaded
        case .loaded(let commit): self = .catchingUp(since: commit)
        }
    }

    /// The freshness lists and timelines render.
    package var freshness: StreamFreshness {
        switch self {
        case .live: .live
        case .catchingUp(let since): .catchingUp(since: since)
        case .neverLoaded: .neverLoaded
        }
    }
}

/// One lease's stream freshness reporter (PN 1.3.5, lease-scoped; CR-W13-164, CR-W13-169): it folds what the lease
/// learns into `FreshnessFacts` and reports every change of what they show to the environment's `FreshnessReporting`,
/// for its account. The sync engine's `SyncWatch` of every run hands it the engine's freshness, health and committed
/// units; `follow(_:)` runs as a child of the lease and hands it the process's path, and
/// `follow(_:of:)` the coordinator's connectivity of the account's homeserver.
///
/// The report is made inside the lock, so the board receives the changes in the order they happened even when the
/// engine and the followers report at once (the board's own lock is a leaf: it only wakes its watchers).
///
/// ```swift
/// let freshness = AccountFreshness(account: key, reporting: environment.freshness, path: PathAvailability(conditions.path))
/// let observer = SyncWatch(watchdog: watchdog, liveness: liveness, freshness: freshness)
/// group.addTask { await freshness.follow(conditions) }
/// group.addTask { await freshness.follow(environment.network.connectivity, of: account.homeserver) }
/// ```
package final class AccountFreshness: Sendable {
    /// The account.
    package let account: AccountKey
    /// Where changes go.
    private let reporting: any FreshnessReporting
    /// The facts and what was last reported.
    private let state: Mutex<FreshnessState>

    /// A reporter for `account` to `reporting`, starting on a path that is `path`, before the engine reported anything.
    package init(account: AccountKey, reporting: any FreshnessReporting, path: PathAvailability) {
        self.account = account
        self.reporting = reporting
        state = Mutex(FreshnessState(facts: FreshnessFacts(path: path)))
    }

    /// What the facts show now (diagnostics and tests).
    package var shown: ShownFreshness {
        state.withLock { $0.facts.shown }
    }

    /// The bootstrap job reported `standing`: passed on as it comes, since only the job reports it.
    package func bootstrapReported(_ standing: SnapshotStanding) {
        reporting.report(standing, for: account)
    }

    /// The engine reported `freshness`.
    package func engineReported(_ freshness: StreamFreshness) {
        apply { $0.engineReported(freshness) }
    }

    /// The engine's health changed to `health`.
    package func healthChanged(_ health: SyncHealth) {
        apply { $0.healthChanged(health) }
    }

    /// A unit of a server answer committed (a sync segment or a bootstrap chunk).
    package func answerCommitted() {
        apply { $0.answerCommitted() }
    }

    /// The process's path is now `availability`.
    package func pathChanged(_ availability: PathAvailability) {
        apply { $0.pathChanged(availability) }
    }

    /// The coordinator's connectivity of the account's homeserver is now `connectivity`.
    package func connectivityChanged(_ connectivity: Connectivity) {
        apply { $0.connectivityChanged(connectivity) }
    }

    /// Follows the process's path from `conditions` until the calling task is cancelled (the lease ends). It subscribes
    /// before it reads the path now, so no change between the lease's construction and this loop is lost; a change seen
    /// twice is no change. The stream is tracked (backbone 3.7), so the loop parks as a tracked wait.
    package func follow(_ conditions: ProcessConditions) async {
        let changes = conditions.subscribe()
        pathChanged(PathAvailability(conditions.path))
        for await change in changes {
            if case .path(let status) = change {
                pathChanged(PathAvailability(status))
            }
        }
    }

    /// Follows `source`'s connectivity of `homeserver`, the account's, until the calling task is cancelled (the lease
    /// ends): the coordinator outlives leases, so a new lease starts from what it knows now.
    package func follow(_ source: any ConnectivitySource, of homeserver: HomeserverURL) async {
        await source.follow(homeserver) { connectivity in
            connectivityChanged(connectivity)
        }
    }

    /// Applies `change` and reports what the facts show when it changed and is known.
    private func apply(_ change: (inout FreshnessFacts) -> Void) {
        state.withLock { state in
            change(&state.facts)
            let shown = state.facts.shown
            guard shown != state.reported, case .known(let standing) = shown else {
                return
            }
            state.reported = shown
            reporting.report(standing, for: account)
        }
    }
}

/// What one lease knows about its stream, and the standing that shows (DC 6.3; CR-W13-164, CR-W13-169): the sync
/// engine's own reports, whether its answers are errors, the coordinator's connectivity of the homeserver, and the
/// process's network path.
///
/// The engine sees neither the path nor the homeserver's reach: with no satisfied path its request waits at the
/// coordinator's connectivity gate (ES 1.3.1) without failing, and the first two requests in a row that fail at the
/// connection are retried at once. The coordinator's connectivity model sees both, for every request of the homeserver (ES 1.3.7):
/// `pathUnsatisfied` while the path is down, `unknown` once it returns until an answer arrives (STARTUP-10),
/// `serverUnreachable` after two connection-level failures in a row while it is up, and `online` at any HTTP answer, a
/// 5xx or a rate limit included. So the stream is offline with no satisfied path, from the coordinator's
/// `pathUnsatisfied` until its next answer (the reconnect: the network epoch 2 s after the path returns, then the
/// engine's immediate request), and while the coordinator says `serverUnreachable`; the engine's own `offline` (it
/// backs off from the third connection failure in a row) is an unreachable homeserver too, since a missing path holds
/// requests instead, and any later sign of an answer ends it. An answer that is an error proves the homeserver
/// reachable: three in a row are server trouble beside the engine's last report, never offline
/// (`SyncHealth.serverTrouble`), and unreadable responses and a resource limit are the health surfaces' (ES 1.8.11).
/// Before the engine reports anything the facts show nothing new, and the board keeps what it holds (the app
/// composition's seed from the store, `StoredStream`).
///
/// The reconnect is read in the coordinator's own order (`ServerLink`), never from the order in which the lease's two
/// followers deliver the path and the connectivity: each follows its own stream, so either may run ahead, and an
/// `online` the facts paired with a later path report would leave the stream offline for as long as the server answered
/// with errors (CR-W13-169's review). The path itself only says `noPath` while it is unsatisfied: the coordinator
/// publishes its connectivity only for a homeserver it has heard from or failed to reach, and before that the lease's
/// own path is the only one it has.
package struct FreshnessFacts: Sendable, Equatable {
    /// The engine's last report of the stream this lease, its own `offline` aside.
    package private(set) var engine = EngineFreshness.unreported
    /// Whether the engine's latest word is its own `offline`, with no sign of an answer since.
    package private(set) var connection = EngineConnection.working
    /// Whether the engine's latest answers are errors.
    package private(set) var answers = ServerAnswers.usable
    /// The account's homeserver as the coordinator's connectivity shows it, in the coordinator's order.
    package private(set) var link = ServerLink.unproven
    /// The process's path as this lease last heard it.
    package private(set) var path: PathAvailability

    /// The facts of a lease that starts on a path that is `path`, before the engine or the coordinator reported anything.
    package init(path: PathAvailability) {
        self.path = path
    }

    /// What the board shows.
    package var shown: ShownFreshness {
        switch (path, link, connection, engine) {
        case (.unsatisfied, _, _, _), (_, .pathLost, _, _): .known(.noPath)
        case (_, .unreachable, _, _), (_, _, .failingFast, _): .known(.serverUnreachable)
        case (_, _, _, .unreported): .nothingNew
        case (_, _, _, .reported(let stream)): .known(answers.standing(stream))
        }
    }

    /// The engine reported `freshness`: its own `offline` says its requests fail at the connection, and any other value
    /// is the stream's freshness and ends that.
    package mutating func engineReported(_ freshness: StreamFreshness) {
        switch freshness {
        case .offline: connection = .failingFast
        case .live: engineReported(stream: .live)
        case .catchingUp(let since): engineReported(stream: .catchingUp(since: since))
        case .neverLoaded: engineReported(stream: .neverLoaded)
        }
    }

    /// The engine's health is `health`: only `serverTrouble` says its answers are errors, and every health the engine
    /// reports follows an answer it got (an indexed document, refusing answers, unreadable ones, a resource limit), so it
    /// ends the engine's own `offline`.
    package mutating func healthChanged(_ health: SyncHealth) {
        switch health {
        case .serverTrouble: answers = .failing
        case .healthy, .unreadableResponses, .resourceLimited: answers = .usable
        }
        connection = .working
    }

    /// A unit of a server answer committed: the server answered, which ends the engine's own `offline`.
    package mutating func answerCommitted() {
        connection = .working
    }

    /// The process's path is now `availability`.
    package mutating func pathChanged(_ availability: PathAvailability) {
        path = availability
    }

    /// The coordinator's connectivity of the homeserver is now `connectivity`: an `online` after any other state is an
    /// answer the coordinator heard, which ends the engine's own `offline` as well.
    package mutating func connectivityChanged(_ connectivity: Connectivity) {
        let followed = link.following(connectivity)
        if case .answered = followed, link != .answered {
            connection = .working
        }
        link = followed
    }

    /// The engine's report of `stream`, which is not its own `offline`.
    private mutating func engineReported(stream: ReachableFreshness) {
        engine = .reported(stream)
        connection = .working
    }
}

/// The engine's last report of the stream in a lease, its own `offline` aside (`EngineConnection` holds that).
package enum EngineFreshness: Sendable, Equatable {
    /// Nothing reported yet this lease.
    case unreported
    /// The last value reported.
    case reported(ReachableFreshness)
}

/// Whether the engine says its requests fail at the connection (DC 6.3 failure table: it backs off from connection
/// failures that return within a second and reports `offline`).
package enum EngineConnection: Sendable, Equatable {
    /// It does not, or a sign of an answer arrived since it did (its own news, its health, a committed unit, the
    /// coordinator's `online`).
    case working
    /// Its latest word is its own `offline`, and nothing since shows an answer.
    case failingFast
}

/// Whether the engine's latest `/sync` answers are errors.
package enum ServerAnswers: Sendable, Equatable {
    /// They are read, or too few failed to say otherwise.
    case usable
    /// Three in a row were errors (`SyncHealth.serverTrouble`).
    case failing

    /// The standing of a stream that is `stream` while the homeserver answers like this.
    func standing(_ stream: ReachableFreshness) -> StreamStanding {
        switch self {
        case .usable: .answering(stream)
        case .failing: .serverTrouble(stream)
        }
    }
}

/// The account's homeserver as the coordinator's connectivity shows the lease (ES 1.3.7), followed in the order the
/// coordinator published it: its `unknown` means a reconnect after `pathUnsatisfied`, and nothing yet at the start.
package enum ServerLink: Sendable, Equatable {
    /// Nothing says either way: the coordinator's `unknown` before it heard from or failed to reach the homeserver.
    case unproven
    /// An HTTP answer arrived since the path last returned (`online`).
    case answered
    /// The coordinator's path went unsatisfied and no answer arrived since: its `pathUnsatisfied`, and the `unknown`
    /// after it while the path's return waits for an answer (STARTUP-10).
    case pathLost
    /// Two connection-level failures in a row with the path satisfied (`serverUnreachable`).
    case unreachable

    /// The link once the coordinator says `connectivity`: `unknown` after a lost path is still the reconnect, and
    /// otherwise nothing proven.
    func following(_ connectivity: Connectivity) -> ServerLink {
        switch (connectivity, self) {
        case (.online, _): .answered
        case (.serverUnreachable, _): .unreachable
        case (.pathUnsatisfied, _), (.unknown, .pathLost): .pathLost
        case (.unknown, .unproven), (.unknown, .answered), (.unknown, .unreachable): .unproven
        }
    }
}

/// What a lease's facts show the board.
package enum ShownFreshness: Sendable, Equatable {
    /// Nothing the lease learned changes the board (no engine report yet on a satisfied path).
    case nothingNew
    /// The board shows this.
    case known(StreamStanding)
}

/// A lease's facts and the value last reported for them.
private struct FreshnessState: Sendable {
    /// The facts.
    var facts: FreshnessFacts
    /// What was last reported; nothing yet at first.
    var reported = ShownFreshness.nothingNew
}

/// The path of the work conditions as the freshness facts take it.
extension PathAvailability {
    /// `status` of the process's work conditions (`ProcessConditions.path`).
    init(_ status: FabricWork.PathStatus) {
        switch status {
        case .satisfied: self = .satisfied
        case .unsatisfied: self = .unsatisfied
        }
    }
}
