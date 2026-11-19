package import FabricAPI
package import FabricCore
internal import FabricNet
package import FabricStore
package import FabricWork
internal import Synchronization

/// The conditions outside the store that decide when one account's remote steps may run (backbone 4.4, 4.6): the
/// process's network path and wakes (from `SystemEvents`, through `ProcessConditions`) and the account's credential
/// generation (from the credential store), as the intent engine's `WorkConditions`.
///
/// Both sources publish into one broadcast of the account, so the engine reads one stream: the account runtime runs
/// the two `follow` methods as children of the lease, over subscriptions it took when it built its helpers.
///
/// ```swift
/// let conditions = AccountWorkConditions(process: processConditions, generation: current)
/// let events = processConditions.subscribe()
/// let generations = credentials.generationChanges(key)
/// group.addTask { await conditions.follow(events) }
/// group.addTask { await conditions.follow(generations, of: key, in: credentials) }
/// let engine = IntentEngine(..., conditions: conditions, ...)
/// ```
package final class AccountWorkConditions: WorkConditions {
    /// The process's path and wakes.
    private let process: ProcessConditions
    /// The account's credential epoch.
    private let epoch: Mutex<CredentialEpoch>
    /// Every change, for the engine.
    private let changes = TrackedFanOut<WorkConditionEvent>(buffering: .bufferingNewest(64))

    /// Conditions of one account over `process`, starting at credential `generation`.
    package init(process: ProcessConditions, generation: CredentialEpoch) {
        self.process = process
        epoch = Mutex(generation)
    }

    /// The conditions now.
    package func current() -> WorkConditionSnapshot {
        WorkConditionSnapshot(path: process.path, credentials: epoch.withLock { $0 })
    }

    /// Path, wake and credential changes as they happen.
    package func events() -> TrackedStream<WorkConditionEvent> {
        changes.subscribe()
    }

    /// Asks the engine to try intent `id` again at once if it waits out a retry delay (`WorkConditionEvent.retryNow`).
    package func retryNow(_ id: IntentID) {
        changes.publish(.retryNow(id))
    }

    /// Forwards the process's path changes and wakes that `events` brings until the calling task is cancelled.
    /// `events` is the process conditions' `subscribe()`, taken before the call (when the lease builds its helpers), so
    /// no change between then and this task's start is missed.
    package func follow(_ events: TrackedStream<WorkConditionEvent>) async {
        for await event in events {
            changes.publish(event)
        }
    }

    /// Follows the account's credential generations until `generations` ends (the lease ends): first the generation
    /// `credentials` holds now, then each one `generations` announces. `generations` is `credentials`'s
    /// `generationChanges(account)`, subscribed before the call; the source replays nothing, so reading after
    /// subscribing is what keeps a generation announced before the subscription (the attach's, or a refresh before the
    /// lease's first request) from leaving the epoch stale. An announcement queued between the subscription and the read
    /// can be older than the generation read; generations only grow, so it is ignored (`adopt`). The stream is tracked,
    /// so the loop parks as a tracked wait between announcements.
    package func follow(
        _ generations: TrackedStream<CredentialGeneration>, of account: AccountKey, in credentials: any CredentialSource
    ) async {
        if case .token(_, let generation, _) = await credentials.current(for: account) {
            adopt(generation)
        }
        for await generation in generations {
            adopt(generation)
        }
    }

    /// Records `generation` as the epoch and publishes the change when it is newer than the epoch. An older or equal
    /// one changes nothing: stepping the epoch back (7, 6, 7) would wake the steps waiting for new credentials for
    /// nothing.
    private func adopt(_ generation: CredentialGeneration) {
        let next = CredentialEpoch(generation.value)
        let changed = epoch.withLock { current -> Bool in
            guard next.value > current.value else {
                return false
            }
            current = next
            return true
        }
        if changed {
            changes.publish(.credentials(next))
        }
    }
}

/// The process's network path, changes of its primary interface and wakes as the work engines and the owner's loops see
/// them (backbone 4.6): fed by the runtime from `SystemEvents`, shared by every account.
package final class ProcessConditions: Sendable {
    /// The path now.
    private let state = Mutex(FabricWork.PathStatus.satisfied)
    /// The primary interface of the last satisfied path reported, none before the first.
    private let interface = Mutex<PrimaryInterface?>(nil)
    /// The continuous clock the time online is measured on; nil where nobody measures it.
    private let clock: OpenedClock?
    /// The time online up to the last path change, and when that change was.
    private let online = Mutex(OnlineTally(before: .zero, since: .zero))
    /// Path changes and wakes.
    private let changes = TrackedFanOut<WorkConditionEvent>(buffering: .bufferingNewest(64))

    /// Conditions on a satisfied path; `time` measures the time online (`onlineTime`), none when absent.
    package init(time: TimeSource? = nil) {
        clock = time.map { OpenedClock.continuous(of: $0) }
    }

    /// The time this process had a network path since it began, on `time`'s continuous clock: it does not move while
    /// the path is unsatisfied, so a bound counted on it counts only time online (a send's wait for a server that does
    /// not answer). Nil when the conditions were made without a clock.
    package var onlineTime: Duration? {
        guard let clock else {
            return nil
        }
        let now = clock.elapsed()
        let up = state.withLock { $0 } == .satisfied
        return online.withLock { tally in tally.before + (up ? now - tally.since : .zero) }
    }

    /// The path now.
    package var path: FabricWork.PathStatus {
        state.withLock { $0 }
    }

    /// Records a system event: a path change, a change of the primary interface of a satisfied path (`networkChanged`),
    /// or a wake.
    package func record(_ event: SystemEvent) {
        switch event {
        case .path(.satisfied(let primary)):
            let wasSatisfied = state.withLock { $0 } == .satisfied
            let previous = interface.withLock { known in
                defer { known = primary }
                return known
            }
            update(.satisfied)
            if wasSatisfied, let previous, previous != primary {
                changes.publish(.networkChanged)
            }
        case .path(.unsatisfied):
            update(.unsatisfied)
        case .didWake:
            changes.publish(.wake)
        case .willSleep, .sessionInactive, .sessionActive, .displaysAsleep, .displaysAwake:
            break
        }
    }

    /// Every later change.
    package func subscribe() -> TrackedStream<WorkConditionEvent> {
        changes.subscribe()
    }

    /// The live subscriptions of `subscribe()` (tests and diagnostics).
    package var subscriberCount: Int {
        changes.subscriberCount
    }

    /// Sets the path and publishes a change.
    private func update(_ path: FabricWork.PathStatus) {
        let now = clock?.elapsed() ?? .zero
        let changed = online.withLock { tally in
            state.withLock { current -> Bool in
                guard current != path else {
                    return false
                }
                if current == .satisfied {
                    tally.before += now - tally.since
                }
                tally.since = now
                current = path
                return true
            }
        }
        if changed {
            changes.publish(.path(path))
        }
    }
}

/// The time online a `ProcessConditions` counted.
private struct OnlineTally: Sendable {
    /// The time online up to `since`.
    var before: Duration
    /// When the path last changed, on the conditions' clock.
    var since: Duration
}
