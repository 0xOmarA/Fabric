package import FabricCore
package import FabricNotify
internal import Foundation
internal import Synchronization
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
    /// Where changes go.
    private let broadcast = HealthBroadcast()

    /// An empty board.
    package init() {}

    /// Records `report` from `source` for `account`; publishes when the account's health changed.
    package func report(_ report: SourceReport, from source: HealthSource, account: AccountKey) {
        let before = health(of: account)
        switch report {
        case .clear: problems[account, default: [:]][source] = nil
        case .problem(let problem): problems[account, default: [:]][source] = problem
        }
        publishIfChanged(account, from: before)
    }

    /// Records whether `account`'s sync is catching up.
    package func reportCatchUp(_ report: CatchUpReport, account: AccountKey) {
        let before = health(of: account)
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

    /// The problem `source` reported for `account`, `.clear` when it reported none.
    package func report(of source: HealthSource, account: AccountKey) -> SourceReport {
        problems[account]?[source].map(SourceReport.problem) ?? .clear
    }

    /// The accounts the board knows.
    package var accounts: [AccountKey] {
        Array(Set(problems.keys).union(progress.keys)).sorted { $0.rawValue < $1.rawValue }
    }

    /// Every later health change, newest first per account; the stream ends when the subscriber stops iterating.
    package nonisolated func changes() -> AsyncStream<HealthSnapshot> {
        broadcast.subscribe()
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

/// The permission as the board knows it.
private enum PermissionReading: Sendable, Equatable {
    /// The monitor has not read it yet: nothing is assumed.
    case notRead
    /// The last read value.
    case read(PresenterAuthorization)
}

/// The board's subscribers: a mutex-guarded set of continuations, so a subscriber that stops iterating is
/// removed synchronously by its termination handler.
private final class HealthBroadcast: Sendable {
    /// Continuations by subscriber.
    private let subscribers = Mutex<[UUID: AsyncStream<HealthSnapshot>.Continuation]>([:])

    /// A broadcast with no subscriber.
    init() {}

    /// A new subscription.
    func subscribe() -> AsyncStream<HealthSnapshot> {
        let (stream, continuation) = AsyncStream<HealthSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let id = UUID()
        subscribers.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.subscribers.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }

    /// Sends `snapshot` to every subscriber.
    func publish(_ snapshot: HealthSnapshot) {
        let continuations = subscribers.withLock { Array($0.values) }
        for continuation in continuations {
            continuation.yield(snapshot)
        }
    }
}
