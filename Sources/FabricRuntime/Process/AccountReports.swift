internal import FabricCore

/// Every account's ownership changes and health, from the moment the reports were opened, for a reporter that runs
/// beside the process runtime: the agent's `agent.sqlite` rows (PN 1.10.2) and the test host's events (PN 4.4).
///
/// Both subscriptions are taken in `open`, which the caller awaits before it starts `ProcessRuntime.run()`: the
/// coordinator publishes each ownership state once and the board publishes each health change once, so a reporter
/// whose own task subscribed later could miss what the runtime did first (an app shows a retired account's
/// `storeIntegrity` as soon as it reads the account set, C13). Health starts with what the board shows at `open`
/// (`HealthBoard.follow()`), then every later change, so a problem reported before the reports were opened is
/// delivered as well; `run(into:)` may start at any time after `open` without losing anything.
///
/// ```swift
/// let reports = await AccountReports.open(coordinator: runtime.coordinator, board: board)
/// group.addTask { await runtime.run() }
/// group.addTask { await reports.run(into: sink) }
/// ```
package struct AccountReports: Sendable {
    /// The coordinator's ownership changes since `open`.
    private let ownership: TrackedStream<OwnershipChange>
    /// The board's health at `open` and every change since.
    private let health: HealthFollowing

    /// Subscribes to `coordinator`'s ownership changes and follows `board`'s health, now.
    package static func open(coordinator: OwnershipCoordinator, board: HealthBoard) async -> AccountReports {
        let ownership = coordinator.stateChanges()
        return AccountReports(ownership: ownership, health: await board.follow())
    }

    /// Reports of the given subscriptions.
    private init(ownership: TrackedStream<OwnershipChange>, health: HealthFollowing) {
        self.ownership = ownership
        self.health = health
    }

    /// Hands every ownership change and every health the board showed at `open` or later to `sink`, until the calling
    /// task is cancelled. Ownership and health go to the sink from two tasks, each in its own order; they are tracked
    /// children of the caller's activity, so a tracked caller parks while both wait (backbone 3.7).
    package func run(into sink: some AccountReportSink) async {
        let ownership = ownership
        let health = health
        await withTrackedTaskGroup(in: Activity.current, of: Void.self) { group in
            group.addTask("accountReports.ownership") {
                for await change in ownership {
                    await sink.ownershipChanged(change)
                }
            }
            group.addTask("accountReports.health") {
                for snapshot in health.current {
                    await sink.healthChanged(snapshot)
                }
                for await snapshot in health.changes {
                    await sink.healthChanged(snapshot)
                }
            }
            await group.waitForAll()
        }
    }
}

/// Where `AccountReports` hands what it follows.
package protocol AccountReportSink: Sendable {
    /// An account's ownership state changed.
    func ownershipChanged(_ change: OwnershipChange) async
    /// An account's health is `snapshot.health`: shown at `open`, or changed since.
    func healthChanged(_ snapshot: HealthSnapshot) async
}
