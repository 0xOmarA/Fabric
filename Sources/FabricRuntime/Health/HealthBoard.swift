package import FabricCore
package import FabricNotify
internal import FabricStore
internal import os

/// The process's delivery-health model (PN 1.10): every source reports into it, and it publishes one
/// `DeliveryHealth` per account (the most important problem, else catch-up progress, else healthy).
///
/// Sources report per account and per source, so one source clearing its problem never hides another's: the
/// watchdog reports `syncStalled` and catch-up progress, the coordinator storage, integrity, ownership and the
/// crash-loop count, the reconciler `posterStalled` (it is the reconciler's `PosterHealthSink`), the custody
/// check the sealing key, and the authorization monitor the one permission both roles share (it is the
/// monitor's `AuthorizationSink`). No failure state is persisted across restarts (backbone 6.4); the agent writes
/// what this board publishes to `agent.sqlite` only so the app can show it.
///
/// ```swift
/// await board.report(.problem(.syncStalled), from: .sync, account: key)
/// let health = await board.health(of: key)        // .degraded(.syncStalled)
/// ```
package actor HealthBoard: AuthorizationSink, PosterHealthSink {
    /// The permission as last read, unknown before the monitor's first read.
    private var permission = PermissionReading.notRead
    /// Problems by account and source.
    private var problems: [AccountKey: [HealthSource: DeliveryProblem]] = [:]
    /// Catch-up progress by account.
    private var progress: [AccountKey: CatchUpProgress] = [:]
    /// The accounts some source has reported on in this process (a clear report included).
    private var reported: Set<AccountKey> = []
    /// Where changes go.
    private let broadcast = TrackedFanOut<HealthSnapshot>(buffering: .bufferingNewest(64))

    /// An empty board.
    package init() {}

    /// Records `report` from `source` for `account`; publishes when the account's health changed.
    package func report(_ report: SourceReport, from source: HealthSource, account: AccountKey) {
        let before = published(account)
        reported.insert(account)
        switch report {
        case .clear: problems[account, default: [:]][source] = nil
        case .problem(let problem): problems[account, default: [:]][source] = problem
        }
        publishIfChanged(account, from: before)
    }

    /// Records whether `account`'s sync is catching up.
    package func reportCatchUp(_ report: CatchUpReport, account: AccountKey) {
        let before = published(account)
        reported.insert(account)
        switch report {
        case .notCatchingUp: progress[account] = nil
        case .catchingUp(let value): progress[account] = value
        }
        publishIfChanged(account, from: before)
    }

    /// Forgets `account` (logged out or removed).
    package func forget(_ account: AccountKey) {
        problems[account] = nil
        progress[account] = nil
        reported.remove(account)
        broadcast.publish(HealthSnapshot(account: account, health: .healthy))
    }

    /// `account`'s delivery health now.
    package func health(of account: AccountKey) -> DeliveryHealth {
        var candidates = Array((problems[account] ?? [:]).values)
        if case .read(let value) = permission, value != .authorized {
            candidates.append(.notificationsNotAuthorized(value))
        }
        if let problem = DeliveryProblem.mostImportant(of: candidates) {
            return .degraded(problem)
        }
        if let catchingUp = progress[account] {
            return .catchingUp(catchingUp)
        }
        return .healthy
    }

    /// The most important problem `account`'s own sources reported, leaving out the permission both roles share:
    /// what the agent's health notice for the account says (PN 1.10.3). A permission that does not allow posting
    /// cannot be announced by a notification, and while it holds no notice is added at all.
    package func accountProblem(of account: AccountKey) -> DeliveryProblem? {
        DeliveryProblem.mostImportant(of: (problems[account] ?? [:]).values)
    }

    /// `accountProblem(of:)`, told apart from an account no source has reported on yet in this process: a process
    /// that just started does not know whether a problem an earlier instance showed is still there (PN 1.10.3).
    package func accountReading(of account: AccountKey) -> AccountReading {
        guard reported.contains(account) else {
            return .unreported
        }
        return accountProblem(of: account).map(AccountReading.problem) ?? .healthy
    }

    /// The problem `source` reported for `account`, `.clear` when it reported none.
    package func report(of source: HealthSource, account: AccountKey) -> SourceReport {
        problems[account]?[source].map(SourceReport.problem) ?? .clear
    }

    /// The accounts the board knows.
    package var accounts: [AccountKey] {
        Array(Set(problems.keys).union(progress.keys).union(reported)).sorted { $0.rawValue < $1.rawValue }
    }

    /// Every later health change, newest first per account; the stream ends when the subscriber stops iterating.
    package nonisolated func changes() -> TrackedStream<HealthSnapshot> {
        broadcast.subscribe()
    }

    /// The health subscribers should show now and every later change, taken in one actor turn so no change falls
    /// between the two or reaches the follower twice. `current` holds every account whose published health is not
    /// `healthy` (a subscriber takes an account nothing was published for as healthy). A subscriber that starts in a
    /// task of its own can start after the process's first reports (an app shows a retired account's
    /// `storeIntegrity` from the registry as soon as its runtime reads the account set, C13), and `changes()` alone
    /// would never hand it those, since a change is published once.
    package func follow() -> HealthFollowing {
        let changes = broadcast.subscribe()
        let current = reported.sorted { $0.rawValue < $1.rawValue }.compactMap { account -> HealthSnapshot? in
            let health = health(of: account)
            return health == .healthy ? nil : HealthSnapshot(account: account, health: health)
        }
        return HealthFollowing(current: current, changes: changes)
    }

    /// The permission changed (`AuthorizationSink`): every account's health may change with it.
    package func authorizationChanged(_ value: PresenterAuthorization) async {
        let before = Dictionary(uniqueKeysWithValues: accounts.map { ($0, health(of: $0)) })
        permission = .read(value)
        for (account, health) in before {
            publishIfChanged(account, from: health)
        }
    }

    /// `account`'s poster progressed or stalled (`PosterHealthSink`).
    package func posterProgressChanged(_ progress: PosterProgress, account: AccountKey) async {
        switch progress {
        case .progressing: report(.clear, from: .poster, account: account)
        case .stalled: report(.problem(.posterStalled), from: .poster, account: account)
        }
    }

    /// The health subscribers last saw for `account`: `healthy` until a source first reports on it, since nothing was
    /// published for it before. A permission read before the account's first report (an app that starts while the
    /// permission is denied and then acquires) already makes its computed health degraded, and comparing with that
    /// would never publish it (PN 1.8.1: `notificationsNotAuthorized` is shown in both roles; PN-S13).
    private func published(_ account: AccountKey) -> DeliveryHealth {
        reported.contains(account) ? health(of: account) : .healthy
    }

    /// Publishes `account`'s health when it differs from `before`, logging the change at notice (backbone 7.1).
    private func publishIfChanged(_ account: AccountKey, from before: DeliveryHealth) {
        let after = health(of: account)
        guard after != before else {
            return
        }
        Log.notifications.notice(
            "delivery health changed: \(String(describing: after), privacy: .public) for account \(account.rawValue, privacy: .private(mask: .hash))")
        Signposts.emit(.notifyHealthChanged)
        broadcast.publish(HealthSnapshot(account: account, health: after))
    }
}

/// What an account's own sources have reported in this process (the shared permission left out).
package enum AccountReading: Sendable, Equatable {
    /// No source has reported on the account since the process started.
    case unreported
    /// Sources reported, and none reports a problem now.
    case healthy
    /// The most important problem the account's sources report.
    case problem(DeliveryProblem)
}

/// Which part of the runtime reported a problem; one problem per source and account.
package enum HealthSource: Sendable, Hashable {
    /// The ownership coordinator: storage, read-only stores, the crash-loop count, ownership unavailable.
    case ownership
    /// The custody check: the sealing key and store integrity.
    case custody
    /// The session (soft logout, EI 1.11).
    case session
    /// The watchdog: `syncStalled`, unreadable responses.
    case sync
    /// The presentation reconciler: `posterStalled`.
    case poster
    /// The account's requests: `resourceLimited` (`ResourceLimitWatch`, CR-W6-16).
    case requests
}

/// What one source reports.
package enum SourceReport: Sendable, Equatable {
    /// Nothing wrong from this source.
    case clear
    /// This problem.
    case problem(DeliveryProblem)
}

/// Whether an account's sync is catching up (shown as progress, never as a problem).
package enum CatchUpReport: Sendable, Equatable {
    /// Not catching up.
    case notCatchingUp
    /// Catching up this way.
    case catchingUp(CatchUpProgress)
}

/// One published health value.
package struct HealthSnapshot: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// Its health.
    package let health: DeliveryHealth
}

/// What `HealthBoard.follow()` hands a follower: the health to show now and every change after it.
package struct HealthFollowing: Sendable {
    /// Every account whose health is not `healthy` now, by account key.
    package let current: [HealthSnapshot]
    /// Every change published after `current` was read.
    package let changes: TrackedStream<HealthSnapshot>
}

/// The permission as the board knows it.
private enum PermissionReading: Sendable, Equatable {
    /// The monitor has not read it yet: nothing is assumed.
    case notRead
    /// The last read value.
    case read(PresenterAuthorization)
}
