/// The task roots of a process (backbone 6.4, lint L8): each root is counted from its creation until its operation ends
/// (backbone 3.7, CR-W13-19).
extension Activity {
    /// Starts an unstructured task that is busy from this call until `operation` returns. The task carries `label` as its
    /// task-local label and its task name, so `snapshot.running` and a hang report name it.
    ///
    /// On an untracked activity the task is a plain task that clears any tracked mark it would inherit, so it never parks
    /// the slot of the tracked task that created it.
    @discardableResult
    package func root<Success: Sendable>(
        _ label: String, priority: TaskPriority? = nil, operation: sending @escaping @isolated(any) () async -> Success
    ) -> Task<Success, Never> {
        switch self {
        case .untracked:
            guard TrackedTaskMark.current != nil else {
                return Task(name: label, priority: priority, operation: operation)
            }
            return Task(name: label, priority: priority) {
                await TrackedTaskMark.$current.withValue(nil) {
                    await operation()
                }
            }
        case .tracked(let ledger):
            let mark = TrackedTaskMark(ledger: ledger, slot: ledger.begin(label), label: label)
            return Task(name: label, priority: priority) {
                defer { ledger.end(mark.slot) }
                return await TrackedTaskMark.$current.withValue(mark) {
                    await operation()
                }
            }
        }
    }

    /// `root` for an operation that throws.
    @discardableResult
    package func throwingRoot<Success: Sendable>(
        _ label: String, priority: TaskPriority? = nil,
        operation: sending @escaping @isolated(any) () async throws -> Success
    ) -> Task<Success, any Error> {
        switch self {
        case .untracked:
            guard TrackedTaskMark.current != nil else {
                return Task(name: label, priority: priority, operation: operation)
            }
            return Task(name: label, priority: priority) {
                try await TrackedTaskMark.$current.withValue(nil) {
                    try await operation()
                }
            }
        case .tracked(let ledger):
            let mark = TrackedTaskMark(ledger: ledger, slot: ledger.begin(label), label: label)
            return Task(name: label, priority: priority) {
                defer { ledger.end(mark.slot) }
                return try await TrackedTaskMark.$current.withValue(mark) {
                    try await operation()
                }
            }
        }
    }
}

extension Activity {
    /// Runs `operation` on the caller's actor with no tracked mark: a plain `Task` created inside a tracked task inherits
    /// the creator's task-local mark, so its waits would park the creator's slot and the ledger would count the creator
    /// idle while it runs. A root that must start as a plain task (FabricPresentation's `ModelTasks` on an untracked
    /// activity, whose tasks start on the main actor in the order they were spawned) wraps its operation here, as
    /// `root(_:operation:)` does for its own untracked tasks.
    ///
    /// ```swift
    /// Task { @MainActor in await Activity.outsideTracking { await body() } }
    /// ```
    package static func outsideTracking(isolation: isolated (any Actor)? = #isolation, _ operation: () async -> Void) async {
        await TrackedTaskMark.$current.withValue(nil) {
            await operation()
        }
    }
}
