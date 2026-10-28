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
