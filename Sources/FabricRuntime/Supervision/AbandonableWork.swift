internal import Synchronization

/// Runs work that may not react to cancellation (a `flock` wait on a dedicated thread, a startup step blocked on a
/// SQLite lock) so that the task waiting for it can stop waiting at once (backbone 3.3, PN 1.13).
///
/// A child of `withTaskGroup` is awaited by its group even after `cancelAll()`, so racing such work against a quit
/// or a bound inside a group returns only when the work returns. Here the work runs in an unstructured task, and
/// the caller waits on a hand-off instead: cancelling the caller resumes it at once with `.abandoned`, cancels the
/// work, and hands whatever the work returns later to `disposeLate` (an obtained lock is released at once).
///
/// This is a task root of backbone 6.4 (allowlisted for lint L8): no structured construct can stop waiting for a
/// child, so the abandoned work needs a task no scope awaits. Its owner is the hand-off: the task ends when the
/// blocking call returns, and its result is either taken by the waiter or disposed of, never dropped.
///
/// ```swift
/// switch await AbandonableWork.run({ await acquire() }, disposingLate: { $0.release() }) {
/// case .finished(let lease): own(lease)
/// case .abandoned: return          // the caller was cancelled; the late lease is released when it comes
/// }
/// ```
package enum AbandonableWork {
    /// Runs `work` and returns its value, or `.abandoned` as soon as the calling task is cancelled; a value the work
    /// returns after that goes to `disposeLate`.
    package static func run<Value: Sendable>(
        _ work: @escaping @Sendable () async -> Value, disposingLate disposeLate: @escaping @Sendable (Value) -> Void
    ) async -> AbandonableOutcome<Value> {
        let handoff = AbandonableHandoff(disposeLate: disposeLate)
        let task = Task { handoff.deliver(await work()) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<AbandonableOutcome<Value>, Never>) in
                handoff.park(continuation)
            }
        } onCancel: {
            task.cancel()
            handoff.abandon()
        }
    }
}

/// What waiting for abandonable work gave.
package enum AbandonableOutcome<Value: Sendable>: Sendable {
    /// The work returned this value while the caller waited.
    case finished(Value)
    /// The caller was cancelled first; the work's value, if it ever comes, was disposed of.
    case abandoned
}

/// The meeting point of the work and its waiter: whichever of the value, the waiter's continuation and the
/// abandonment comes first decides, under one lock, who gets the value.
private final class AbandonableHandoff<Value: Sendable>: Sendable {
    /// Where the hand-off stands.
    private let state = Mutex(HandoffState<Value>.running)
    /// Takes a value nobody waits for any more.
    private let disposeLate: @Sendable (Value) -> Void

    /// A hand-off disposing late values with `disposeLate`.
    init(disposeLate: @escaping @Sendable (Value) -> Void) {
        self.disposeLate = disposeLate
    }

    /// The waiter arrives: resumed at once when the value or the abandonment came first, parked otherwise.
    func park(_ continuation: CheckedContinuation<AbandonableOutcome<Value>, Never>) {
        let immediate = state.withLock { state -> AbandonableOutcome<Value>? in
            switch state {
            case .running:
                state = .parked(continuation)
                return nil
            case .finished(let value):
                state = .settled
                return .finished(value)
            case .abandoned, .parked, .settled:
                // A hand-off has one waiter, so only `abandoned` can be found here.
                return .abandoned
            }
        }
        if let immediate {
            continuation.resume(returning: immediate)
        }
    }

    /// The work returned `value`: handed to the waiter, kept for it, or disposed of when it left.
    func deliver(_ value: Value) {
        let delivery = state.withLock { state -> HandoffDelivery<Value> in
            switch state {
            case .running:
                state = .finished(value)
                return .kept
            case .parked(let continuation):
                state = .settled
                return .resume(continuation)
            case .abandoned, .finished, .settled:
                return .dispose
            }
        }
        switch delivery {
        case .kept: break
        case .resume(let continuation): continuation.resume(returning: .finished(value))
        case .dispose: disposeLate(value)
        }
    }

    /// The waiter was cancelled: resumed with `.abandoned`, and a value already delivered but not taken is disposed.
    func abandon() {
        let abandonment = state.withLock { state -> HandoffAbandonment<Value> in
            switch state {
            case .running:
                state = .abandoned
                return .nothing
            case .parked(let continuation):
                state = .abandoned
                return .resume(continuation)
            case .finished(let value):
                state = .abandoned
                return .dispose(value)
            case .abandoned, .settled:
                return .nothing
            }
        }
        switch abandonment {
        case .nothing: break
        case .resume(let continuation): continuation.resume(returning: .abandoned)
        case .dispose(let value): disposeLate(value)
        }
    }
}

/// Where a hand-off stands.
private enum HandoffState<Value: Sendable>: Sendable {
    /// Neither the value nor the waiter arrived, and nobody abandoned it.
    case running
    /// The waiter waits for the value.
    case parked(CheckedContinuation<AbandonableOutcome<Value>, Never>)
    /// The value arrived before the waiter.
    case finished(Value)
    /// The waiter left; a later value is disposed of.
    case abandoned
    /// The waiter got the value.
    case settled
}

/// What a delivery does outside the lock.
private enum HandoffDelivery<Value: Sendable>: Sendable {
    /// The value waits for the waiter.
    case kept
    /// The waiter gets the value.
    case resume(CheckedContinuation<AbandonableOutcome<Value>, Never>)
    /// Nobody waits: the value is disposed of.
    case dispose
}

/// What an abandonment does outside the lock.
private enum HandoffAbandonment<Value: Sendable>: Sendable {
    /// Nothing to do.
    case nothing
    /// The parked waiter is resumed with `.abandoned`.
    case resume(CheckedContinuation<AbandonableOutcome<Value>, Never>)
    /// A value delivered before the waiter arrived is disposed of.
    case dispose(Value)
}
