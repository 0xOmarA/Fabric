package import FabricAPI
package import FabricCore
internal import FabricStore
package import FabricWork
internal import Synchronization

/// The conditions outside the store that decide when one account's remote steps may run (backbone 4.4, 4.6): the
/// process's network path and wakes (from `SystemEvents`, through `ProcessConditions`) and the account's credential
/// generation (from the credential store), as the intent engine's `WorkConditions`.
///
/// Both sources publish into one broadcast of the account, so the engine reads one stream: the account runtime runs
/// `follow(process:)` and `follow(_:)` as children of the lease.
///
/// ```swift
/// let conditions = AccountWorkConditions(process: processConditions, generation: current)
/// group.addTask { await conditions.follow(process: processConditions) }
/// group.addTask { await conditions.follow(credentials.generationChanges(key)) }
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

    /// Forwards the process's path changes and wakes until the calling task is cancelled.
    package func follow(process: ProcessConditions) async {
        for await event in process.subscribe() {
            changes.publish(event)
        }
    }

    /// Follows the account's credential generations until `generations` ends (the lease ends); `CredentialSource`'s
    /// tracked stream, so the loop parks as a tracked wait between announcements.
    package func follow(_ generations: TrackedStream<CredentialGeneration>) async {
        for await generation in generations {
            let next = CredentialEpoch(generation.value)
            let changed = epoch.withLock { current -> Bool in
                guard current != next else {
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
}

/// The process's network path and wakes as the work engines see them (backbone 4.6): fed by the runtime from
/// `SystemEvents`, shared by every account.
package final class ProcessConditions: Sendable {
    /// The path now.
    private let state = Mutex(FabricWork.PathStatus.satisfied)
    /// Path changes and wakes.
    private let changes = TrackedFanOut<WorkConditionEvent>(buffering: .bufferingNewest(64))

    /// Conditions on a satisfied path.
    package init() {}

    /// The path now.
    package var path: FabricWork.PathStatus {
        state.withLock { $0 }
    }

    /// Records a system event: a path change or a wake.
    package func record(_ event: SystemEvent) {
        switch event {
        case .path(.satisfied):
            update(.satisfied)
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

    /// Sets the path and publishes a change.
    private func update(_ path: FabricWork.PathStatus) {
        let changed = state.withLock { current -> Bool in
            guard current != path else {
                return false
            }
            current = path
            return true
        }
        if changed {
            changes.publish(.path(path))
        }
    }
}
