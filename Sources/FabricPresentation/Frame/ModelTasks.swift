/// The one task root of FabricPresentation (backbone 6.4, lint L8): every task a view model starts (its
/// change-feed listener, its off-main jobs, its session watchers) is a child of the model's `ModelTasks`, which
/// cancels them all when the model goes away.
///
/// A model owns exactly one instance and releases it with itself, so no task outlives the window or room it
/// served (C77: opening and closing rooms returns to the baseline). Tasks capture their model weakly; a finished
/// task removes itself, so the table holds only running work.
///
/// ```swift
/// private let tasks = ModelTasks()
/// tasks.spawn { [weak self] in
///     for await _ in wakeups { self?.wake() }
/// }
/// ```
package final class ModelTasks {
    /// The running tasks by number.
    private var running: [UInt64: Task<Void, Never>] = [:]
    /// The number of the last task started.
    private var lastNumber: UInt64 = 0

    /// An empty root.
    package init() {}

    /// The number of tasks still running (tests and diagnostics).
    package var count: Int {
        running.count
    }

    /// Starts `operation` as a task owned by this root; it is cancelled with the root.
    package func spawn(_ operation: sending @escaping @MainActor () async -> Void) {
        lastNumber &+= 1
        let number = lastNumber
        running[number] = Task { [weak self] in
            await operation()
            self?.finished(number)
        }
    }

    /// Cancels every running task.
    package func cancelAll() {
        let tasks = running.values
        running.removeAll()
        for task in tasks {
            task.cancel()
        }
    }

    /// Forgets a task that returned.
    private func finished(_ number: UInt64) {
        running[number] = nil
    }

    /// Cancels whatever still runs when the owning model goes away.
    isolated deinit {
        cancelAll()
    }
}
