package import FabricCore
package import FabricSync
internal import FabricWork
internal import Synchronization

/// Where each account's stream freshness goes (ES 1.8.3; DC 6.3, STARTUP-06): the app's `FreshnessBoard`, which every
/// list and timeline reads. The agent and the test host draw no window, so their roots hear nothing
/// (`NoFreshnessReporting`).
package protocol FreshnessReporting: Sendable {
    /// `account`'s stream is now `freshness`.
    func report(_ freshness: StreamFreshness, for account: AccountKey)
}

/// Nobody hears freshness: the roots that draw no list or timeline (the agent, the test host) and runtime tests of
/// other parts.
package struct NoFreshnessReporting: FreshnessReporting {
    /// The value.
    package init() {}

    /// Discards the report.
    package func report(_ freshness: StreamFreshness, for account: AccountKey) {}
}

/// One lease's stream freshness reporter (PN 1.3.5, lease-scoped; CR-W13-164): it folds what the lease learns into
/// `FreshnessFacts` and reports every change of what they show to the environment's `FreshnessReporting`, for its
/// account. The sync engine's `SyncWatch` of every run hands it the engine's freshness, health and committed units;
/// `follow(_:)` runs as a child of the lease and hands it the process's path.
///
/// The report is made inside the lock, so the board receives the changes in the order they happened even when the
/// engine and the path follower report at once (the board's own lock is a leaf: it only wakes its watchers).
///
/// ```swift
/// let freshness = AccountFreshness(account: key, reporting: environment.freshness, path: PathAvailability(conditions.path))
/// let observer = SyncWatch(watchdog: watchdog, liveness: liveness, freshness: freshness)
/// group.addTask { await freshness.follow(conditions) }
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

    /// Applies `change` and reports what the facts show when it changed and is known.
    private func apply(_ change: (inout FreshnessFacts) -> Void) {
        state.withLock { state in
            change(&state.facts)
            let shown = state.facts.shown
            guard shown != state.reported, case .known(let freshness) = shown else {
                return
            }
            state.reported = shown
            reporting.report(freshness, for: account)
        }
    }
}

/// What one lease knows about its stream, and the freshness that shows (DC 6.3; CR-W13-164): the sync engine's own
/// reports, whether its requests reach the server, and the process's network path.
///
/// The engine sees neither the path nor its health as freshness: with no satisfied path its request waits at the
/// coordinator's connectivity gate (ES 1.3.1) without failing, and an unreachable server is its health
/// (`SyncHealth.serverUnreachable`, three attempts without an answer). So no satisfied path, or an unreachable server,
/// shows `offline` whatever the engine said last. When the path returns, the stream stays `offline` until the engine
/// reports again or commits a unit of a server answer: the reconnect (the coordinator's network epoch 2 s later, then the
/// engine's immediate request) is still in progress, and the engine's last `live` predates the outage. Unreadable
/// responses and a resource limit are answers from the server: they are health problems (ES 1.8.11's banner), not
/// `offline`. Before the engine reports anything on a satisfied path the facts show nothing new, and the board keeps
/// what it holds (the app composition's seed from the store, `StoredStream`).
package struct FreshnessFacts: Sendable, Equatable {
    /// The engine's last report this lease.
    package private(set) var engine = EngineFreshness.unreported
    /// Whether the engine's requests reach the server.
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
        switch (path, reach, engine) {
        case (.unsatisfied, _, _), (.regained, _, _), (.satisfied, .unreachable, _): .known(.offline)
        case (.satisfied, .reachable, .reported(let freshness)): .known(freshness)
        case (.satisfied, .reachable, .unreported): .nothingNew
        }
    }

    /// The engine reported `freshness`: news from the engine after the path returned ends the reconnect.
    package mutating func engineReported(_ freshness: StreamFreshness) {
        engine = .reported(freshness)
        reconnected()
    }

    /// The engine's health is `health`: only `serverUnreachable` means its requests reach no answer.
    package mutating func healthChanged(_ health: SyncHealth) {
        switch health {
        case .serverUnreachable: reach = .unreachable
        case .healthy, .unreadableResponses, .resourceLimited: reach = .reachable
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

/// Whether the sync engine's requests reach an answer.
package enum ServerReach: Sendable, Equatable {
    /// They do, or too few failed to say otherwise.
    case reachable
    /// Three attempts in a row reached no answer (`SyncHealth.serverUnreachable`).
    case unreachable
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
    case known(StreamFreshness)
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
