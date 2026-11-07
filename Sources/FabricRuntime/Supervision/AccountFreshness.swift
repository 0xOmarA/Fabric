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
/// homeserver reachable.
package enum StreamStanding: Sendable, Equatable {
    /// The homeserver answers, or nothing says otherwise, and the stream is this. The engine's own `offline` is never
    /// held here: it is `serverUnreachable`.
    case answering(StreamFreshness)
    /// The homeserver answers with errors (`SyncHealth.serverTrouble`: three `/sync` attempts in a row met a 5xx, a rate
    /// limit or a 4xx with no narrower meaning), and the stream is what the engine last reported: its stored position
    /// is the last answer the server gave that could be applied.
    case serverTrouble(StreamFreshness)
    /// No answer from the homeserver while the path is up (the coordinator's `serverUnreachable`, ES 1.3.7: two
    /// connection-level failures in a row, or the engine backing off from failures that return at once): "Can't reach
    /// example.org · Fabric will keep trying".
    case serverUnreachable
    /// No satisfied path, or it returned and no answer arrived since: "Offline · Fabric will reconnect".
    case noPath

    /// The freshness every list and timeline renders: `offline` for both offline cases.
    package var freshness: StreamFreshness {
        switch self {
        case .answering(let freshness), .serverTrouble(let freshness): freshness
        case .serverUnreachable, .noPath: .offline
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
        apply { $0.reachChanged(ServerReach(connectivity)) }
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
/// engine's own reports, whether its answers are errors, whether the coordinator reaches the homeserver, and the
/// process's network path.
///
/// The engine sees neither the path nor the homeserver's reach: with no satisfied path its request waits at the
/// coordinator's connectivity gate (ES 1.3.1) without failing, and a request that fails at the connection is retried at
/// once. The coordinator's connectivity model counts those failures for every request of the homeserver and says
/// `serverUnreachable` after two in a row while the path is satisfied (ES 1.3.7). So no satisfied path, or an
/// unreachable homeserver, shows offline whatever the engine said last; the engine's own `offline` (it backs off from
/// failures that return within a second) is an unreachable homeserver too, since a missing path holds requests instead.
/// When the path returns, the stream stays offline until the engine reports again or commits a unit of a server answer:
/// the reconnect (the coordinator's network epoch 2 s later, then the engine's immediate request) is still in progress,
/// and the engine's last `live` predates the outage. An answer that is an error (5xx, a rate limit) proves the
/// homeserver reachable: three in a row are server trouble, never offline (`SyncHealth.serverTrouble`), and unreadable
/// responses and a resource limit are the health surfaces' (ES 1.8.11). Before the engine reports anything the facts
/// show nothing new, and the board keeps what it holds (the app composition's seed from the store, `StoredStream`).
package struct FreshnessFacts: Sendable, Equatable {
    /// The engine's last report this lease.
    package private(set) var engine = EngineFreshness.unreported
    /// Whether the engine's latest answers are errors.
    package private(set) var answers = ServerAnswers.usable
    /// Whether the coordinator reaches the account's homeserver.
    package private(set) var reach = ServerReach.reachable
    /// The process's path as this lease saw it change.
    package private(set) var path: LeasePath

    /// The facts of a lease that starts on a path that is `path`, before the engine reported anything.
    package init(path: PathAvailability) {
        switch path {
        case .satisfied: self.path = .satisfied
        case .unsatisfied: self.path = .unsatisfied
        }
    }

    /// What the board shows.
    package var shown: ShownFreshness {
        switch (path, reach, engine, answers) {
        case (.unsatisfied, _, _, _), (.regained, _, _, _): .known(.noPath)
        case (.satisfied, .unreachable, _, _), (.satisfied, .reachable, .reported(.offline), _): .known(.serverUnreachable)
        case (.satisfied, .reachable, .reported(let freshness), .usable): .known(.answering(freshness))
        case (.satisfied, .reachable, .reported(let freshness), .failing): .known(.serverTrouble(freshness))
        case (.satisfied, .reachable, .unreported, _): .nothingNew
        }
    }

    /// The engine reported `freshness`: news from the engine after the path returned ends the reconnect.
    package mutating func engineReported(_ freshness: StreamFreshness) {
        engine = .reported(freshness)
        reconnected()
    }

    /// The engine's health is `health`: only `serverTrouble` says its answers are errors.
    package mutating func healthChanged(_ health: SyncHealth) {
        switch health {
        case .serverTrouble: answers = .failing
        case .healthy, .unreadableResponses, .resourceLimited: answers = .usable
        }
    }

    /// A unit of a server answer committed: the server answered after the path returned.
    package mutating func answerCommitted() {
        reconnected()
    }

    /// The path is now `availability`; satisfied after unsatisfied is a path regained, not yet a reconnect.
    package mutating func pathChanged(_ availability: PathAvailability) {
        switch (availability, path) {
        case (.unsatisfied, _): path = .unsatisfied
        case (.satisfied, .unsatisfied): path = .regained
        case (.satisfied, .regained), (.satisfied, .satisfied): break
        }
    }

    /// The coordinator's reach of the homeserver is now `reach`.
    package mutating func reachChanged(_ reach: ServerReach) {
        self.reach = reach
    }

    /// A regained path whose reconnect the engine's news or a committed answer proved.
    private mutating func reconnected() {
        if case .regained = path {
            path = .satisfied
        }
    }
}

/// The engine's last freshness report in a lease.
package enum EngineFreshness: Sendable, Equatable {
    /// Nothing reported yet this lease.
    case unreported
    /// The last value reported.
    case reported(StreamFreshness)
}

/// Whether the engine's latest `/sync` answers are errors.
package enum ServerAnswers: Sendable, Equatable {
    /// They are read, or too few failed to say otherwise.
    case usable
    /// Three in a row were errors (`SyncHealth.serverTrouble`).
    case failing
}

/// Whether the coordinator's requests reach the account's homeserver (ES 1.3.7).
package enum ServerReach: Sendable, Equatable {
    /// They do, or nothing says otherwise: `online`, `unknown`, and `pathUnsatisfied`, which the path itself shows.
    case reachable
    /// Two connection-level failures in a row with the path satisfied (`Connectivity.serverUnreachable`).
    case unreachable

    /// The reach `connectivity` says.
    package init(_ connectivity: Connectivity) {
        switch connectivity {
        case .serverUnreachable: self = .unreachable
        case .online, .unknown, .pathUnsatisfied: self = .reachable
        }
    }
}

/// The process's path as one lease saw it change.
package enum LeasePath: Sendable, Equatable {
    /// Satisfied, and no reconnect is pending.
    case satisfied
    /// Unsatisfied.
    case unsatisfied
    /// Satisfied again after unsatisfied, with no answer from the server since.
    case regained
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
