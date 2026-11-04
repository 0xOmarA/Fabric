internal import Synchronization

/// Whether a process's tracked tasks are counted, so a test clock can tell when everything it set in motion has reached
/// its next wait (backbone 3.7, CR-W13-19).
///
/// A tracked task (an `Activity.root`, a child of a tracked task group) is busy from its creation until it parks at a
/// tracked wait (`WakeSignal`, `TrackedStream`, `TrackedContinuation`, `ExternalWait`, `SystemSleep`, a tracked group's
/// `next()`) and busy again from the moment its waker takes it. `quiescent()` returns when no tracked task is busy, so a
/// manual clock wakes one sleeper, awaits quiescence and knows the sleeper's work is done, with no yields and no polling.
///
/// The rule that keeps the count honest: a parker registers its wait and then parks, inside the critical section of the
/// primitive it waits on; a waker unparks the task inside the critical section in which it takes the waiter, before it
/// resumes it. The count therefore never reads zero while a wake is in flight.
///
/// Production uses `.untracked`: every hook is one branch and nothing is counted. Work on a dedicated thread, an actor
/// hop or a raw continuation stays busy, which is correct: busy means "has not reached a declared wait".
///
/// ```swift
/// let activity = Activity.tracked()
/// let loop = activity.root("sync.loop") { await engine.run() }
/// await activity.quiescent()
/// ```
package enum Activity: Sendable {
    /// Nothing is counted: production and every source built over the system clocks.
    case untracked
    /// Tracked tasks are counted in the ledger.
    case tracked(ActivityLedger)

    /// A tracked activity with a fresh ledger.
    package static func tracked() -> Activity {
        .tracked(ActivityLedger())
    }

    /// Returns at once when no tracked task is busy, otherwise when the busy count next reaches zero or the calling task
    /// is cancelled. Called from an untracked task (a test, a host's control line): a tracked caller is busy itself.
    package func quiescent() async {
        switch self {
        case .untracked:
            return
        case .tracked(let ledger):
            await ledger.quiescent()
        }
    }

    /// Returns at once when no tracked task is busy and none is parked at an external wait, otherwise when that next
    /// holds (`reached`) or the calling task is cancelled (`cancelled`); an untracked activity counts nothing and is
    /// reached at once. The answer tells a caller that races it against another wait why it returned.
    ///
    /// `quiescent()` returns while a request to a real server is in flight, which is right for a manual clock (time
    /// must not wait for the outside). A wait for an outcome is different: work parked at an external wait still has
    /// something to do once the answer comes, so only this stronger state means that nothing more happens without a
    /// new stimulus (`CommitWait.until(feed:idle:_:)` in FabricTestStore fails at it). Called from an untracked task.
    package func idle() async -> ActivityWaitEnd {
        switch self {
        case .untracked:
            .reached
        case .tracked(let ledger):
            await ledger.idle()
        }
    }

    /// Returns at once when no tracked task is busy and every task parked at an external wait waits on one of `sources`,
    /// otherwise when that next holds (`reached`) or the calling task is cancelled (`cancelled`); an untracked activity
    /// counts nothing and is reached at once. Called from an untracked task.
    ///
    /// Between `quiescent()` and `idle()`: a test host settles while its requests are on the wire (`net.exchange`, the
    /// server's to answer) but not while a local external wait runs (a Keychain lane, a child process), whose answer comes
    /// without any stimulus and would make the host busy again after it had answered (PN 4.4 `settle`).
    package func quiescent(waitingOnlyOn sources: Set<String>) async -> ActivityWaitEnd {
        switch self {
        case .untracked:
            .reached
        case .tracked(let ledger):
            await ledger.quiescent(waitingOnlyOn: sources)
        }
    }

    /// The counts and labels now; `nil` for an untracked activity, which counts nothing.
    package var snapshot: ActivitySnapshot? {
        switch self {
        case .untracked:
            nil
        case .tracked(let ledger):
            ledger.snapshot()
        }
    }

    /// How many times the busy count has fallen to zero and whether `condition` holds, read at one moment without
    /// listing a label; `nil` for an untracked activity, which counts nothing. A settle that reads several activities
    /// after every wake (an in-process rig's, docs/TESTING.md 2 "Processes") compares these, where a `snapshot` sorts
    /// and copies every task's label and costs more than the work a wake does.
    package func reading(_ condition: ActivityCondition) -> ActivityReading? {
        switch self {
        case .untracked:
            nil
        case .tracked(let ledger):
            ledger.reading(condition)
        }
    }

    /// The label of the calling task when it is tracked, for logs and hang reports.
    package static var currentLabel: String? {
        TrackedTaskMark.current?.label
    }

    /// The activity the calling task is counted in: its ledger when it is a tracked task, `.untracked` otherwise.
    ///
    /// A component that races two of its caller's waits in a group but holds no clock of its own (an account
    /// departure, a guest's queue), or that runs inside its caller's task and fans out into children
    /// (`ServerFactsJob`'s concurrent reads), opens the group in its caller's activity: the children are then counted
    /// wherever the caller is, and a tracked caller parks at `next()` instead of staying busy behind untracked children.
    package static var current: Activity {
        TrackedTaskMark.current.map { .tracked($0.ledger) } ?? .untracked
    }
}

/// Why a wait for a state of an `Activity` returned.
package enum ActivityWaitEnd: Sendable, Equatable {
    /// The state held.
    case reached
    /// The waiting task was cancelled before it held.
    case cancelled
}

/// A state of an activity that a waiter waits for or a reading reports on.
package enum ActivityCondition: Sendable, Hashable {
    /// No tracked task is busy (`Activity.quiescent()`).
    case quiescent
    /// No tracked task is busy and none is parked at an external wait (`Activity.idle()`).
    case idle
    /// No tracked task is busy and every external wait is on one of these sources (`Activity.quiescent(waitingOnlyOn:)`).
    case quiescentWaitingOnlyOn(Set<String>)
}

/// Whether an `ActivityCondition` holds at the moment of a reading.
package enum ActivityConditionState: Sendable, Hashable {
    /// It holds.
    case holds
    /// It does not: a task is busy, or one is parked at an external wait the condition does not allow.
    case unmet
}

/// An activity's quiescence count and one condition's state, read at one moment (`Activity.reading(_:)`): two readings
/// differ when a task ran in between (the count moved) or the state changed.
package struct ActivityReading: Sendable, Equatable {
    /// How many times the busy count has fallen to zero.
    package let quiescences: Int
    /// The condition's state.
    package let condition: ActivityConditionState

    /// The reading of `quiescences` quiescences with the condition `condition`; tests build the reading they expect.
    package init(quiescences: Int, condition: ActivityConditionState) {
        self.quiescences = quiescences
        self.condition = condition
    }
}

/// The counts of a tracked activity at one moment (backbone 3.7): the hang report and the exact live-task count of leak
/// checks.
package struct ActivitySnapshot: Sendable, Equatable {
    /// Tracked tasks that have not reached a tracked wait.
    package let busy: Int
    /// Tracked tasks that exist, busy or parked.
    package let live: Int
    /// Ended children of tracked non-discarding task groups whose result no `next()` has taken yet. The group still
    /// holds each one, so a loop that adds children and never awaits them shows here as a count that grows with every
    /// child, where `live` (operations not yet returned) stays flat (BB CR-W13-14).
    package let retained: Int
    /// How many times the busy count has fallen to zero: a parker that lets go before it registers, or a waker that
    /// resumes before it counts the task, shows as an extra or a missing quiescence.
    package let quiescences: Int
    /// Bookkeeping faults: a task unparked that was not parked, or a task that ended while parked. Always zero when
    /// every tracked wait follows the rule.
    package let imbalances: Int
    /// Labels of the busy tasks, oldest first.
    package let running: [String]
    /// Labels of the parked tasks, oldest first.
    package let parked: [String]
    /// The sources of the external waits now pending (a request in flight, a real sleep), oldest task first.
    package let external: [String]
}

/// The shared count behind a tracked `Activity` (backbone 3.7).
package final class ActivityLedger: Sendable {
    /// Every tracked task and the quiescence waiters.
    private let state = Mutex(LedgerState())

    /// An empty ledger: nothing busy.
    package init() {}

    /// Counts a new busy task and returns its slot. Called by the creator before the task starts, so the count never
    /// misses a task that has not run yet.
    func begin(_ label: String) -> Int {
        state.withLock { state in
            state.nextSlot += 1
            state.slots[state.nextSlot] = SlotState(label: label)
            state.busy += 1
            return state.nextSlot
        }
    }

    /// Removes a finished task.
    func end(_ slot: Int) {
        let waiters = state.withLock { state -> [CheckedContinuation<ActivityWaitEnd, Never>] in
            guard let ended = state.slots.removeValue(forKey: slot) else {
                state.imbalances += 1
                return []
            }
            if ended.parks != 0 {
                state.imbalances += 1
            }
            return ended.parks <= 0 ? state.lowered() : state.idleWaitersIfIdle()
        }
        waiters.forEach { $0.resume(returning: .reached) }
    }

    /// The task of `slot` reached a tracked wait; `external` names the source when the wait is external.
    func park(_ slot: Int, external: String?) {
        let waiters = state.withLock { state -> [CheckedContinuation<ActivityWaitEnd, Never>] in
            guard var parking = state.slots[slot] else {
                state.imbalances += 1
                return []
            }
            parking.parks += 1
            parking.external = external
            state.slots[slot] = parking
            return parking.parks == 1 ? state.lowered() : []
        }
        waiters.forEach { $0.resume(returning: .reached) }
    }

    /// The task of `slot` was taken by its waker and is about to run.
    func unpark(_ slot: Int) {
        state.withLock { state in
            guard var waking = state.slots[slot] else {
                state.imbalances += 1
                return
            }
            waking.parks -= 1
            waking.external = nil
            state.slots[slot] = waking
            if waking.parks == 0 {
                state.busy += 1
            } else {
                state.imbalances += 1
            }
        }
    }

    /// A child of a tracked non-discarding group ended with no `next()` waiting for it: the group holds it until one
    /// takes it.
    func childRetained() {
        state.withLock { $0.retained += 1 }
    }

    /// A `next()` took a child that had ended unconsumed.
    func retainedChildTaken() {
        state.withLock { $0.retained -= 1 }
    }

    /// Waits for the busy count to reach zero.
    func quiescent() async {
        _ = await wait(for: .quiescent)
    }

    /// Waits until the busy count is zero and no task is parked at an external wait.
    func idle() async -> ActivityWaitEnd {
        await wait(for: .idle)
    }

    /// Waits until the busy count is zero and every external wait is on one of `sources`.
    func quiescent(waitingOnlyOn sources: Set<String>) async -> ActivityWaitEnd {
        await wait(for: .externalOnlyOn(sources))
    }

    /// Registers a waiter for `condition` unless it holds already or the calling task is cancelled, and parks it
    /// until it holds or the task is cancelled.
    private func wait(for condition: LedgerCondition) async -> ActivityWaitEnd {
        let ticket = state.withLock { state -> Int in
            state.nextWaiter += 1
            return state.nextWaiter
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ActivityWaitEnd, Never>) in
                let now = state.withLock { state -> ActivityWaitEnd? in
                    if state.holds(condition) {
                        return .reached
                    }
                    if Task.isCancelled {
                        return .cancelled
                    }
                    state.waiters[ticket] = LedgerWaiter(condition: condition, continuation: continuation)
                    return nil
                }
                if let now {
                    continuation.resume(returning: now)
                }
            }
        } onCancel: {
            let waiter = state.withLock { $0.waiters.removeValue(forKey: ticket) }
            waiter?.continuation.resume(returning: .cancelled)
        }
    }

    /// The quiescence count and the state of `condition` now.
    func reading(_ condition: ActivityCondition) -> ActivityReading {
        let ledgerCondition = LedgerCondition(condition)
        return state.withLock { state in
            ActivityReading(quiescences: state.quiescences, condition: state.holds(ledgerCondition) ? .holds : .unmet)
        }
    }

    /// The counts and labels now.
    func snapshot() -> ActivitySnapshot {
        state.withLock { state in
            let ordered = state.slots.sorted { $0.key < $1.key }.map(\.value)
            return ActivitySnapshot(
                busy: state.busy, live: state.slots.count, retained: state.retained, quiescences: state.quiescences,
                imbalances: state.imbalances,
                running: ordered.filter { $0.parks <= 0 }.map(\.label),
                parked: ordered.filter { $0.parks > 0 }.map(\.label),
                external: ordered.compactMap(\.external))
        }
    }
}

/// The ledger's mutable state.
private struct LedgerState {
    /// Live tracked tasks by slot, in creation order of their keys.
    var slots: [Int: SlotState] = [:]
    /// The last slot handed out.
    var nextSlot = 0
    /// Tasks whose `parks` is zero or less.
    var busy = 0
    /// Ended group children that no `next()` has taken.
    var retained = 0
    /// Times `busy` fell to zero.
    var quiescences = 0
    /// Bookkeeping faults seen.
    var imbalances = 0
    /// Quiescence and idleness waiters by ticket.
    var waiters: [Int: LedgerWaiter] = [:]
    /// The last waiter ticket handed out.
    var nextWaiter = 0

    /// Whether `condition` holds now.
    func holds(_ condition: LedgerCondition) -> Bool {
        switch condition {
        case .quiescent: busy == 0
        case .idle: busy == 0 && !slots.values.contains { $0.external != nil }
        case .externalOnlyOn(let sources): busy == 0 && slots.values.allSatisfy { $0.external.map(sources.contains) ?? true }
        }
    }

    /// One busy task fewer; when none is left, counts the quiescence and hands back the waiters whose condition now
    /// holds.
    mutating func lowered() -> [CheckedContinuation<ActivityWaitEnd, Never>] {
        busy -= 1
        guard busy == 0 else {
            return []
        }
        quiescences += 1
        return takenHolding()
    }

    /// The waiters to resume after a parked task ended (an imbalance) and took its external wait with it.
    mutating func idleWaitersIfIdle() -> [CheckedContinuation<ActivityWaitEnd, Never>] {
        takenHolding()
    }

    /// Removes and returns the waiters whose condition holds now.
    private mutating func takenHolding() -> [CheckedContinuation<ActivityWaitEnd, Never>] {
        let tickets = waiters.filter { holds($0.value.condition) }.keys
        return tickets.compactMap { waiters.removeValue(forKey: $0)?.continuation }
    }
}

/// What a ledger waiter waits for.
private enum LedgerCondition: Equatable {
    /// No tracked task is busy (`Activity.quiescent()`).
    case quiescent
    /// No tracked task is busy and none is parked at an external wait (`Activity.idle()`).
    case idle
    /// No tracked task is busy and every external wait is on one of these sources
    /// (`Activity.quiescent(waitingOnlyOn:)`).
    case externalOnlyOn(Set<String>)

    /// The ledger's form of `condition`.
    init(_ condition: ActivityCondition) {
        switch condition {
        case .quiescent: self = .quiescent
        case .idle: self = .idle
        case .quiescentWaitingOnlyOn(let sources): self = .externalOnlyOn(sources)
        }
    }
}

/// One task waiting in `Activity.quiescent()` or `Activity.idle()`.
private struct LedgerWaiter {
    /// What it waits for.
    let condition: LedgerCondition
    /// Its continuation.
    let continuation: CheckedContinuation<ActivityWaitEnd, Never>
}

/// One tracked task.
private struct SlotState {
    /// The task's label.
    let label: String
    /// Waits entered minus wakes taken: 1 while parked, 0 while running.
    var parks = 0
    /// The source of the external wait the task is parked at.
    var external: String?
}

/// The tracked task the current task is, carried as a task-local so every tracked wait it reaches parks the right slot
/// without an `Activity` being passed to the primitive.
///
/// Task-locals are inherited by child tasks: tracked groups and roots set their own mark (or clear it for an untracked
/// activity), and raw task groups, `async let` and unstructured tasks are forbidden outside FabricCore/Time (lint L23),
/// so no untracked task ever parks a tracked task's slot.
struct TrackedTaskMark: Sendable {
    /// The ledger that counts the task.
    let ledger: ActivityLedger
    /// The task's slot.
    let slot: Int
    /// The task's label.
    let label: String

    /// The mark of the calling task.
    @TaskLocal static var current: TrackedTaskMark?
}

/// The calling tracked task's handle for parking at a wait (backbone 3.7): the primitive takes it when the wait starts,
/// parks it right after registering the wait and gives it to the waker, which unparks it before resuming the waiter.
package struct ParkToken: Sendable {
    /// The ledger that counts the task.
    private let ledger: ActivityLedger
    /// The task's slot.
    private let slot: Int

    /// The calling task's token, `nil` when the task is not tracked (nothing to count).
    package static var current: ParkToken? {
        TrackedTaskMark.current.map { ParkToken(ledger: $0.ledger, slot: $0.slot) }
    }

    /// A token for a slot.
    init(ledger: ActivityLedger, slot: Int) {
        self.ledger = ledger
        self.slot = slot
    }

    /// The task reached a tracked wait whose waker is a tracked task. Call after registering the wait, inside the same
    /// critical section.
    package func park() {
        ledger.park(slot, external: nil)
    }

    /// The task reached a wait that something outside the tracked tasks ends (a request in flight, a real sleep, a
    /// platform callback): idle while it waits, listed under `external` in the snapshot.
    package func park(external source: String) {
        ledger.park(slot, external: source)
    }

    /// The waker took the task: counts it busy again. Call inside the critical section that takes the waiter, before
    /// resuming it.
    package func unpark() {
        ledger.unpark(slot)
    }
}
