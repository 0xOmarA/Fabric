internal import Synchronization

/// Task groups whose children are tracked tasks of an `Activity` (backbone 3.7, CR-W13-19).
///
/// A child is busy from `addTask` until its operation returns. A parent that is itself a tracked task of the same
/// activity parks while it awaits `next()` with no finished child left to consume, and while it waits for the last
/// children at the end of a discarding group's scope; the child whose end lets it go unparks it before ending its own
/// count, so the busy count never touches zero between a child's end and the parent's resumption. Each wrapper drains
/// its own children before the scope ends, so the implicit wait of the standard group never runs untracked.
///
/// On an untracked activity the wrappers are the standard groups plus one branch per call.
///
/// ```swift
/// let first = await withTrackedTaskGroup(in: time.activity, of: Outcome.self) { group in
///     group.addTask("fetch.primary") { await primary() }
///     group.addTask("fetch.fallback") { await fallback() }
///     defer { group.cancelAll() }
///     return await group.next()
/// }
/// ```
package func withTrackedTaskGroup<ChildTaskResult: Sendable, GroupResult>(
    in activity: Activity, of childTaskResultType: ChildTaskResult.Type,
    returning returnType: GroupResult.Type = GroupResult.self,
    body: (inout TrackedTaskGroup<ChildTaskResult>) async -> GroupResult
) async -> GroupResult {
    await withTaskGroup(of: ChildTaskResult.self, returning: GroupResult.self) { group in
        var tracked = TrackedTaskGroup(group: group, tracking: GroupTracking(activity, keeping: .untilTaken))
        let result = await body(&tracked)
        while await tracked.next() != nil {}
        return result
    }
}

/// `withTrackedTaskGroup` for children that throw. A body that throws `Failure` cancels the remaining children,
/// awaits them and rethrows; on a normal return the remaining children are awaited and their results and errors
/// dropped, as the standard group does.
package func withTrackedThrowingTaskGroup<ChildTaskResult: Sendable, GroupResult, Failure: Error>(
    in activity: Activity, of childTaskResultType: ChildTaskResult.Type,
    returning returnType: GroupResult.Type = GroupResult.self,
    body: (inout TrackedThrowingTaskGroup<ChildTaskResult>) async throws(Failure) -> GroupResult
) async throws(Failure) -> GroupResult {
    let outcome = await withThrowingTaskGroup(of: ChildTaskResult.self, returning: Result<GroupResult, Failure>.self) {
        group in
        var tracked = TrackedThrowingTaskGroup(group: group, tracking: GroupTracking(activity, keeping: .untilTaken))
        let outcome: Result<GroupResult, Failure>
        do throws(Failure) {
            outcome = .success(try await body(&tracked))
        } catch {
            tracked.cancelAll()
            outcome = .failure(error)
        }
        await tracked.drain()
        return outcome
    }
    return try outcome.get()
}

/// A discarding group whose children are tracked tasks: the parent parks at the end of the scope until the last
/// child has ended.
package func withTrackedDiscardingTaskGroup<GroupResult>(
    in activity: Activity, returning returnType: GroupResult.Type = GroupResult.self,
    body: (inout TrackedDiscardingTaskGroup) async -> GroupResult
) async -> GroupResult {
    await withDiscardingTaskGroup(returning: GroupResult.self) { group in
        let tracking = GroupTracking(activity, keeping: .freedAtOnce)
        var tracked = TrackedDiscardingTaskGroup(group: group, tracking: tracking)
        let result = await body(&tracked)
        tracked.tracking.willAwaitAll()
        return result
    }
}

/// `withTrackedDiscardingTaskGroup` for children that throw: the first child error cancels the group and is thrown
/// once every child has ended, as the standard group does.
package func withTrackedThrowingDiscardingTaskGroup<GroupResult>(
    in activity: Activity, returning returnType: GroupResult.Type = GroupResult.self,
    body: (inout TrackedThrowingDiscardingTaskGroup) async throws -> GroupResult
) async throws -> GroupResult {
    try await withThrowingDiscardingTaskGroup(returning: GroupResult.self) { group in
        let tracking = GroupTracking(activity, keeping: .freedAtOnce)
        var tracked = TrackedThrowingDiscardingTaskGroup(group: group, tracking: tracking)
        do {
            let result = try await body(&tracked)
            tracked.tracking.willAwaitAll()
            return result
        } catch {
            tracked.cancelAll()
            tracked.tracking.willAwaitAll()
            throw error
        }
    }
}

/// The group handed to a `withTrackedTaskGroup` body.
package struct TrackedTaskGroup<ChildTaskResult: Sendable> {
    /// The standard group, used only within the body's scope.
    private var group: TaskGroup<ChildTaskResult>
    /// How children and the parent are counted.
    private let tracking: GroupTracking

    /// Wraps the group of one scope.
    init(group: TaskGroup<ChildTaskResult>, tracking: GroupTracking) {
        self.group = group
        self.tracking = tracking
    }

    /// Adds a child labelled `label`, busy from now until `operation` returns.
    package mutating func addTask(
        _ label: String, priority: TaskPriority? = nil,
        operation: sending @escaping @isolated(any) () async -> ChildTaskResult
    ) {
        switch tracking.child(label) {
        case .plain:
            group.addTask(name: label, priority: priority, operation: operation)
        case .clearingMark:
            group.addTask(name: label, priority: priority) {
                await TrackedTaskMark.$current.withValue(nil) { await operation() }
            }
        case .tracked(let mark, let book):
            group.addTask(name: label, priority: priority) {
                defer { book.finished(mark.slot) }
                return await TrackedTaskMark.$current.withValue(mark) { await operation() }
            }
        }
    }

    /// Adds a child unless the group is cancelled; whether it was added.
    package mutating func addTaskUnlessCancelled(
        _ label: String, priority: TaskPriority? = nil,
        operation: sending @escaping @isolated(any) () async -> ChildTaskResult
    ) -> Bool {
        guard !group.isCancelled else {
            return false
        }
        addTask(label, priority: priority, operation: operation)
        return true
    }

    /// The next child result, `nil` when no child is left. The parent parks while it waits for a child that has not
    /// ended.
    package mutating func next() async -> ChildTaskResult? {
        tracking.willAwaitNext()
        return await group.next()
    }

    /// Awaits every remaining child, dropping their results.
    package mutating func waitForAll() async {
        while await next() != nil {}
    }

    /// Cancels every child.
    package func cancelAll() {
        group.cancelAll()
    }

    /// Whether the group was cancelled.
    package var isCancelled: Bool {
        group.isCancelled
    }

    /// Whether no child is left to await.
    package var isEmpty: Bool {
        group.isEmpty
    }
}

/// The group handed to a `withTrackedThrowingTaskGroup` body.
package struct TrackedThrowingTaskGroup<ChildTaskResult: Sendable> {
    /// The standard group, used only within the body's scope.
    private var group: ThrowingTaskGroup<ChildTaskResult, any Error>
    /// How children and the parent are counted.
    private let tracking: GroupTracking

    /// Wraps the group of one scope.
    init(group: ThrowingTaskGroup<ChildTaskResult, any Error>, tracking: GroupTracking) {
        self.group = group
        self.tracking = tracking
    }

    /// Adds a child labelled `label`, busy from now until `operation` returns or throws.
    package mutating func addTask(
        _ label: String, priority: TaskPriority? = nil,
        operation: sending @escaping @isolated(any) () async throws -> ChildTaskResult
    ) {
        switch tracking.child(label) {
        case .plain:
            group.addTask(name: label, priority: priority, operation: operation)
        case .clearingMark:
            group.addTask(name: label, priority: priority) {
                try await TrackedTaskMark.$current.withValue(nil) { try await operation() }
            }
        case .tracked(let mark, let book):
            group.addTask(name: label, priority: priority) {
                defer { book.finished(mark.slot) }
                return try await TrackedTaskMark.$current.withValue(mark) { try await operation() }
            }
        }
    }

    /// Adds a child unless the group is cancelled; whether it was added.
    package mutating func addTaskUnlessCancelled(
        _ label: String, priority: TaskPriority? = nil,
        operation: sending @escaping @isolated(any) () async throws -> ChildTaskResult
    ) -> Bool {
        guard !group.isCancelled else {
            return false
        }
        addTask(label, priority: priority, operation: operation)
        return true
    }

    /// The next child result, `nil` when no child is left; rethrows a child's error.
    package mutating func next() async throws -> ChildTaskResult? {
        tracking.willAwaitNext()
        return try await group.next()
    }

    /// Awaits every remaining child and throws the first child error once all have ended.
    package mutating func waitForAll() async throws {
        var firstError: (any Error)?
        while !group.isEmpty {
            do {
                while try await next() != nil {}
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError {
            throw firstError
        }
    }

    /// Awaits every remaining child, dropping results and errors.
    mutating func drain() async {
        while !group.isEmpty {
            _ = try? await next()
        }
    }

    /// Cancels every child.
    package func cancelAll() {
        group.cancelAll()
    }

    /// Whether the group was cancelled.
    package var isCancelled: Bool {
        group.isCancelled
    }

    /// Whether no child is left to await.
    package var isEmpty: Bool {
        group.isEmpty
    }
}

/// The group handed to a `withTrackedDiscardingTaskGroup` body.
package struct TrackedDiscardingTaskGroup {
    /// The standard group, used only within the body's scope.
    private var group: DiscardingTaskGroup
    /// How children and the parent are counted.
    fileprivate let tracking: GroupTracking

    /// Wraps the group of one scope.
    fileprivate init(group: DiscardingTaskGroup, tracking: GroupTracking) {
        self.group = group
        self.tracking = tracking
    }

    /// Adds a child labelled `label`, busy from now until `operation` returns.
    package mutating func addTask(
        _ label: String, priority: TaskPriority? = nil, operation: sending @escaping @isolated(any) () async -> Void
    ) {
        switch tracking.child(label) {
        case .plain:
            group.addTask(name: label, priority: priority, operation: operation)
        case .clearingMark:
            group.addTask(name: label, priority: priority) {
                await TrackedTaskMark.$current.withValue(nil) { await operation() }
            }
        case .tracked(let mark, let book):
            group.addTask(name: label, priority: priority) {
                defer { book.finished(mark.slot) }
                await TrackedTaskMark.$current.withValue(mark) { await operation() }
            }
        }
    }

    /// Cancels every child.
    package func cancelAll() {
        group.cancelAll()
    }

    /// Whether the group was cancelled.
    package var isCancelled: Bool {
        group.isCancelled
    }
}

/// The group handed to a `withTrackedThrowingDiscardingTaskGroup` body.
package struct TrackedThrowingDiscardingTaskGroup {
    /// The standard group, used only within the body's scope.
    private var group: ThrowingDiscardingTaskGroup<any Error>
    /// How children and the parent are counted.
    fileprivate let tracking: GroupTracking

    /// Wraps the group of one scope.
    fileprivate init(group: ThrowingDiscardingTaskGroup<any Error>, tracking: GroupTracking) {
        self.group = group
        self.tracking = tracking
    }

    /// Adds a child labelled `label`, busy from now until `operation` returns or throws.
    package mutating func addTask(
        _ label: String, priority: TaskPriority? = nil,
        operation: sending @escaping @isolated(any) () async throws -> Void
    ) {
        switch tracking.child(label) {
        case .plain:
            group.addTask(name: label, priority: priority, operation: operation)
        case .clearingMark:
            group.addTask(name: label, priority: priority) {
                try await TrackedTaskMark.$current.withValue(nil) { try await operation() }
            }
        case .tracked(let mark, let book):
            group.addTask(name: label, priority: priority) {
                defer { book.finished(mark.slot) }
                try await TrackedTaskMark.$current.withValue(mark) { try await operation() }
            }
        }
    }

    /// Cancels every child.
    package func cancelAll() {
        group.cancelAll()
    }

    /// Whether the group was cancelled.
    package var isCancelled: Bool {
        group.isCancelled
    }
}

/// What the standard group under a tracked group does with a child whose operation returned.
enum EndedChildren: Sendable, Equatable {
    /// Holds it, with its result, until a `next()` takes it (`TaskGroup`, `ThrowingTaskGroup`): the ledger counts it as
    /// retained meanwhile.
    case untilTaken
    /// Frees it at once (`DiscardingTaskGroup`, `ThrowingDiscardingTaskGroup`).
    case freedAtOnce
}

/// How one group's children and parent are counted.
enum GroupTracking: Sendable {
    /// Untracked activity under an untracked parent: the standard group.
    case plain
    /// Untracked activity under a tracked parent: children clear the mark they would inherit.
    case clearingMark
    /// Tracked activity: children get slots and the book links them to the parent.
    case tracked(GroupBook)

    /// The tracking of a group opened by the calling task on `activity` that keeps its ended children as `keeping`
    /// says.
    init(_ activity: Activity, keeping: EndedChildren) {
        let parent = TrackedTaskMark.current
        switch activity {
        case .untracked:
            self = parent == nil ? .plain : .clearingMark
        case .tracked(let ledger):
            let token = parent.flatMap { $0.ledger === ledger ? ParkToken(ledger: ledger, slot: $0.slot) : nil }
            self = .tracked(GroupBook(ledger: ledger, parent: token, keeping: keeping))
        }
    }

    /// How a child labelled `label` starts; counts it busy when tracked.
    func child(_ label: String) -> ChildStart {
        switch self {
        case .plain:
            .plain
        case .clearingMark:
            .clearingMark
        case .tracked(let book):
            .tracked(book.added(label), book)
        }
    }

    /// The parent is about to await `next()`.
    func willAwaitNext() {
        guard case .tracked(let book) = self else {
            return
        }
        book.willAwaitNext()
    }

    /// The parent is about to wait for every remaining child at the end of a discarding group's scope.
    func willAwaitAll() {
        guard case .tracked(let book) = self else {
            return
        }
        book.willAwaitAll()
    }
}

/// How one child of a group starts.
enum ChildStart {
    /// As a standard child.
    case plain
    /// As a standard child that clears the tracked mark it inherits.
    case clearingMark
    /// As a tracked task with its mark, reporting its end to the book.
    case tracked(TrackedTaskMark, GroupBook)
}

/// The counts one tracked group's parent and children share.
final class GroupBook: Sendable {
    /// The ledger that counts the children.
    private let ledger: ActivityLedger
    /// The parent's token when the parent is a tracked task of the same ledger.
    private let parent: ParkToken?
    /// Whether the standard group under the book holds an ended child until `next()` takes it.
    private let keeping: EndedChildren
    /// Children added and not ended, ended and not consumed, and what the parent waits for.
    private let state = Mutex(GroupState())

    /// A book for a group of `ledger` opened by `parent`.
    init(ledger: ActivityLedger, parent: ParkToken?, keeping: EndedChildren) {
        self.ledger = ledger
        self.parent = parent
        self.keeping = keeping
    }

    /// Counts a new child busy and returns its mark.
    func added(_ label: String) -> TrackedTaskMark {
        state.withLock { state in
            state.pending += 1
            return TrackedTaskMark(ledger: ledger, slot: ledger.begin(label), label: label)
        }
    }

    /// A child's operation returned: lets a waiting parent go (unparked before the child's count ends), or leaves the
    /// result for the parent's next `next()`.
    func finished(_ slot: Int) {
        state.withLock { state in
            state.pending -= 1
            switch state.waiting {
            case .nothing where keeping == .untilTaken:
                state.unconsumed += 1
                ledger.childRetained()
            case .nothing:
                break
            case .next:
                state.waiting = .nothing
                parent?.unpark()
            case .all where state.pending == 0:
                state.waiting = .nothing
                parent?.unpark()
            case .all:
                break
            }
            ledger.end(slot)
        }
    }

    /// The parent awaits `next()`: it parks unless an ended child is still unconsumed or no child is left.
    func willAwaitNext() {
        state.withLock { state in
            if state.unconsumed > 0 {
                state.unconsumed -= 1
                ledger.retainedChildTaken()
                return
            }
            guard state.pending > 0 else {
                return
            }
            state.waiting = .next
            parent?.park()
        }
    }

    /// The parent waits for every remaining child at the end of a discarding group's scope: it parks while any is left.
    func willAwaitAll() {
        state.withLock { state in
            guard state.pending > 0 else {
                return
            }
            state.waiting = .all
            parent?.park()
        }
    }
}

/// A tracked group's shared counts.
private struct GroupState {
    /// Children added whose operation has not returned.
    var pending = 0
    /// Children whose operation returned and whose result no `next()` has taken yet.
    var unconsumed = 0
    /// What the parent is parked waiting for.
    var waiting = ParentWait.nothing
}

/// What a tracked group's parent is parked waiting for.
private enum ParentWait {
    /// Not parked on the group.
    case nothing
    /// The next child to end.
    case next
    /// The last child to end.
    case all
}
