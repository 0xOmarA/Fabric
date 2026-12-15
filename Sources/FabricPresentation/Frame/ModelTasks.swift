package import FabricCore
internal import Synchronization

/// The one task root of FabricPresentation (backbone 6.4, lint L8): every task a view model starts (its
/// change-feed listener, its off-main jobs, its session watchers) is a child of the model's `ModelTasks`, which
/// cancels them all when the model goes away.
///
/// A model owns exactly one instance and releases it with itself, so no task outlives the window or room it
/// served (C77: opening and closing rooms returns to the baseline). Tasks capture their model weakly. A task stays in
/// the table until its operation returns, a cancelled one included: cancelling asks a task to stop, and the count must
/// not read zero while a cancelled poll or request is still unwinding (backbone 3.7, CR-W13-41).
///
/// `untilRunning(atMost:)` and `settled()` are the event-driven waits for that count: each finished task re-checks the
/// waiters, so a test or a quit path waits for the model's work to end instead of yielding in a loop.
///
/// ```swift
/// private let tasks = ModelTasks()
/// tasks.spawn { [weak self] in
///     for await _ in wakeups { self?.wake() }
/// }
/// await tasks.settled()      // a test: every task this root started has returned
/// ```
package final class ModelTasks {
    /// The tasks whose operation has not returned, cancelled ones included, by number.
    private var running: [UInt64: Task<Void, Never>] = [:]
    /// The number of the last task started.
    private var lastNumber: UInt64 = 0
    /// The waits for the count to fall, by ticket.
    private var waiters: [UInt64: CountFallWaiter] = [:]
    /// The ticket of the last wait.
    private var lastTicket: UInt64 = 0
    /// The tasks of the roots counting in this root's census whose operation has not returned (`tasks.modelTasks`,
    /// backbone 6.4): a task counts from its spawn until its operation returns, even after its model went away, so a
    /// listener a closed room or window failed to end shows as one live task per room or window.
    private let live: LiveCounter
    /// The activity the root's tasks are counted in: its census's (the composition's `TimeSource.activity`), or, for a
    /// root with a census nobody reads (a form or sheet model, a view controller), the activity of the task that made
    /// it (`Activity.current`: a form a composition on a manual clock builds). Every `spawn` is a root of it (backbone
    /// 3.7), so on a manual clock a model's jobs keep the activity busy until they hand their result back, and its
    /// listeners park at the tracked waits they wait on; production's activity is untracked.
    private let activity: Activity

    /// An empty root counting its tasks in `census`.
    ///
    /// A model built over an account's `ChangeFeed` passes the feed's census, which is its composition's: the live
    /// queries, the timeline, room list, member, thread, reader, typing and server-notice models, the account session,
    /// its settings, calls, verifications and migration progress. The window shell (built before the composition
    /// exists), the sign-in and form sheets and FabricUI's view controllers receive no feed and keep the default, a
    /// census nobody reads (backbone 6.4).
    package init(census: ResourceCensus = .standalone()) {
        live = census.counter(CensusName("tasks.modelTasks"))
        switch census.activity {
        case .tracked: activity = census.activity
        case .untracked: activity = Activity.current
        }
    }

    /// The number of tasks whose operation has not returned, cancelled ones included (tests and diagnostics).
    package var count: Int {
        running.count
    }

    /// The number of waits still parked on the count (tests and diagnostics): a wait leaves the table when it ends,
    /// whether the count fell or its task was cancelled, so cancelled waits do not pile up behind a task that never ends.
    package var waitCount: Int {
        waiters.count
    }

    /// Starts `operation` as a task owned by this root; it is cancelled with the root. On a tracked activity (a
    /// composition on a manual clock) the task is a root of it, busy until it reaches a tracked wait or returns.
    package func spawn(_ operation: sending @escaping @MainActor () async -> Void) {
        _ = spawnCancellable(operation)
    }

    /// `spawn(_:)`, returning a handle that cancels this task alone (an account's presentation work when the account
    /// leaves); the task stays counted until its operation returns.
    package func spawnCancellable(_ operation: sending @escaping @MainActor () async -> Void) -> ModelTask {
        lastNumber &+= 1
        let number = lastNumber
        let live = live
        live.opened()
        let body: @MainActor () async -> Void = { [weak self] in
            await operation()
            live.closed()
            self?.finished(number)
        }
        let task: Task<Void, Never>
        switch activity {
        case .untracked:
            // Production: a plain task inherits the main actor, so the model's tasks start in the order it spawned them. It
            // clears the tracked mark it would inherit from a tracked spawner (a composition on a manual clock building
            // the window), so its waits never park the spawner's slot.
            task = Task { @MainActor in
                await Activity.outsideTracking { await body() }
            }
        case .tracked:
            task = activity.root("model", operation: body)
        }
        running[number] = task
        return ModelTask(task: task)
    }

    /// Runs `body` on a later turn of the main actor, as a task of this root: what an observation's `onChange` re-arms
    /// with, so the re-read sees the changed value. On a manual clock's activity the task is tracked, so the clock's rest
    /// waits for the re-read (a `DispatchQueue.main` hop is invisible to it and could let a test read the state before
    /// the follower applied it); in production it is a plain main-actor task, run after the work already queued.
    package func onNextTurn(_ body: @escaping @MainActor () -> Void) {
        spawn { body() }
    }

    /// Starts `operation` as a tracked task of `activity` named `label` (backbone 3.7), owned by this root like a `spawn`.
    ///
    /// A deadline of a form sleeps this way: on a manual clock the sleeping task parks, and `advance` returns only after
    /// the woken task has ended the attempt, so a test reads the timed-out state right after moving the clock. Only work
    /// that waits on tracked waits alone may be tracked: a task parked on anything else keeps the activity busy.
    package func spawn(tracked activity: Activity, _ label: String, _ operation: sending @escaping @MainActor () async -> Void) {
        _ = spawnCancellable(tracked: activity, label, operation)
    }

    /// A named tracked task with a handle for stopping just this operation.
    package func spawnCancellable(
        tracked activity: Activity, _ label: String, _ operation: sending @escaping @MainActor () async -> Void
    ) -> ModelTask {
        lastNumber &+= 1
        let number = lastNumber
        let live = live
        live.opened()
        let body: @MainActor () async -> Void = { [weak self] in
            await operation()
            live.closed()
            self?.finished(number)
        }
        let task = activity.root(label, operation: body)
        running[number] = task
        return ModelTask(task: task)
    }

    /// Cancels every running task. Each stays counted until its operation returns.
    package func cancelAll() {
        for task in running.values {
            task.cancel()
        }
    }

    /// Returns `.reached` once at most `limit` tasks run (at once when that already holds), re-checked each time a task
    /// returns, or `.cancelled` when the calling task is cancelled first. A task spawned while the caller waits counts
    /// too, so the wait covers work that work starts.
    @discardableResult
    package func untilRunning(atMost limit: Int) async -> TasksWaitEnd {
        guard running.count > limit else {
            return .reached
        }
        lastTicket &+= 1
        let ticket = lastTicket
        let slot = WaitSlot()
        let end = await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<TasksWaitEnd, Never>) in
                guard slot.arm(resumer) else {
                    resumer.resume(returning: .cancelled)
                    return
                }
                waiters[ticket] = CountFallWaiter(limit: limit, resumer: resumer)
            }
        } onCancel: {
            slot.cancel()
        }
        // A cancelled wait leaves its entry behind; dropping it keeps the table to the waits still parked.
        waiters[ticket] = nil
        return end
    }

    /// Returns once every task of this root has returned, the ones started while waiting included: `untilRunning(atMost:
    /// 0)`. A root whose task waits forever (a feed listener) never settles, so a model settles its finite work only.
    @discardableResult
    package func settled() async -> TasksWaitEnd {
        await untilRunning(atMost: 0)
    }

    /// Forgets a task that returned and ends the waits its end satisfies.
    private func finished(_ number: UInt64) {
        running[number] = nil
        let count = running.count
        let reached = waiters.filter { count <= $0.value.limit }
        for ticket in reached.keys {
            waiters[ticket] = nil
        }
        for waiter in reached.values {
            waiter.resumer.resume(returning: .reached)
        }
    }

    /// Cancels whatever still runs when the owning model goes away.
    isolated deinit {
        cancelAll()
    }
}

/// One task of a `ModelTasks` root, which its spawner may cancel alone.
nonisolated package struct ModelTask: Sendable {
    /// The task.
    fileprivate let task: Task<Void, Never>

    /// Asks the task to stop; its root counts it until its operation returns.
    package func cancel() {
        task.cancel()
    }
}

/// How a wait of `ModelTasks` ended.
nonisolated package enum TasksWaitEnd: Sendable, Equatable {
    /// The count fell to the limit.
    case reached
    /// The waiting task was cancelled first.
    case cancelled
}

/// One wait for the count of a `ModelTasks` to fall to `limit`.
private struct CountFallWaiter {
    /// The most tasks that may still run.
    let limit: Int
    /// Ends the wait.
    let resumer: TrackedResumer<TasksWaitEnd, Never>
}

/// Hands one wait's resumer to its cancellation handler, which runs on any thread and may come before the resumer
/// exists; the first resumption of the resumer wins, so a cancellation racing a finished task ends the wait once.
nonisolated private final class WaitSlot: Sendable {
    /// Where the wait stands.
    private let state = Mutex(WaitSlotState.pending)

    /// A wait whose resumer is not known yet.
    init() {}

    /// Stores `resumer` for a later cancellation; `false` when the cancellation came first.
    func arm(_ resumer: TrackedResumer<TasksWaitEnd, Never>) -> Bool {
        state.withLock { state in
            switch state {
            case .pending:
                state = .armed(resumer)
                return true
            case .armed, .cancelled:
                return false
            }
        }
    }

    /// Ends the wait with `.cancelled`, now or when the resumer arrives.
    func cancel() {
        let armed = state.withLock { state -> TrackedResumer<TasksWaitEnd, Never>? in
            defer { state = .cancelled }
            guard case .armed(let resumer) = state else {
                return nil
            }
            return resumer
        }
        armed?.resume(returning: .cancelled)
    }
}

/// The stages of a `WaitSlot`.
nonisolated private enum WaitSlotState: Sendable {
    /// Neither the resumer nor a cancellation has arrived.
    case pending
    /// The resumer is stored.
    case armed(TrackedResumer<TasksWaitEnd, Never>)
    /// The waiting task was cancelled.
    case cancelled
}
