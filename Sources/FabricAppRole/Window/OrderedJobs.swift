internal import FabricPresentation

/// Work the window carries out one job at a time, in the order it was asked for: the composer's `/ban`, `/kick` and
/// `/unban`, whose moderation reads the room's rules from the store before it records its command, so two commands typed
/// one after the other (a `/ban` and then an `/unban` of the same person) are recorded in the order they were typed.
///
/// A job starts once the one before it returned; the jobs run as one task of the queue's own task root, cancelled with
/// the queue.
///
/// ```swift
/// moderations.run { try? await slash.moderate(bob, .ban, reason: reason, in: room) }
/// ```
@MainActor
package final class OrderedJobs {
    /// The jobs not started yet, oldest first.
    private var pending: [@MainActor () async -> Void] = []
    /// Whether a task is running the jobs.
    private var draining = false
    /// The task root of the running task.
    private let tasks = ModelTasks()

    /// An empty queue.
    package init() {}

    /// Whether every job asked for has returned (tests and diagnostics): false from `run(_:)` until the last job ends.
    package var isIdle: Bool {
        pending.isEmpty && !draining
    }

    /// Runs `job` after every job asked for before it.
    package func run(_ job: @escaping @MainActor () async -> Void) {
        pending.append(job)
        guard !draining else {
            return
        }
        draining = true
        tasks.spawn { [weak self] in
            await self?.drain()
        }
    }

    /// Runs the pending jobs one after the other until none is left.
    private func drain() async {
        while !pending.isEmpty {
            let job = pending.removeFirst()
            await job()
        }
        draining = false
    }
}
