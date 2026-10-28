import Observation
import Synchronization

/// Suspends until `read` returns something other than `old`, woken by the model's own observation callbacks rather
/// than by polling a clock.
///
/// The check and the registration happen on the main actor without a suspension between them, so a change cannot
/// slip in unobserved.
@MainActor
func untilChanged<Value: Equatable>(_ read: @escaping @MainActor () -> Value, from old: Value) async {
    while read() == old {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            withObservationTracking {
                _ = read()
            } onChange: {
                continuation.resume()
            }
        }
    }
}

/// Suspends until `count` returns at most `target`, yielding the main actor between checks so the tasks it counts can
/// run to their end, or until the test is cancelled (its time limit ran out, which then fails on the count).
///
/// A task that ends gives no observation callback, so its end is awaited by yielding rather than by `untilChanged`.
@MainActor
func untilAtMost(_ target: Int, _ count: @MainActor () -> Int) async {
    while count() > target, !Task.isCancelled {
        await Task.yield()
    }
}

/// Suspends until `done` holds, woken by the model's own observation callbacks of what `done` reads rather than by
/// polling or yielding; cancellation (the test's time limit running out, which then fails on what it asserts) ends the
/// wait.
///
/// The check and the registration happen on the main actor without a suspension between them, so a change cannot slip
/// in unobserved.
@MainActor
func untilObserved(_ done: @MainActor () -> Bool) async {
    while !done(), !Task.isCancelled {
        let gate = ObservationGate()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                gate.arm(continuation)
                withObservationTracking {
                    _ = done()
                } onChange: {
                    gate.open()
                }
            }
        } onCancel: {
            gate.open()
        }
    }
}

/// One wait for a change, opened by an observation callback or by cancellation, before or after its continuation is
/// armed; the continuation resumes exactly once.
private final class ObservationGate: Sendable {
    /// Where the wait stands.
    private let stage = Mutex(ObservationGateStage.waiting)

    /// Hands in the continuation, resuming it at once when the gate opened already.
    func arm(_ continuation: CheckedContinuation<Void, Never>) {
        let resumeNow = stage.withLock { stage -> Bool in
            guard case .waiting = stage else {
                return true
            }
            stage = .armed(continuation)
            return false
        }
        if resumeNow {
            continuation.resume()
        }
    }

    /// Opens the gate, resuming the armed continuation if there is one.
    func open() {
        let armed = stage.withLock { stage -> CheckedContinuation<Void, Never>? in
            defer { stage = .opened }
            guard case .armed(let continuation) = stage else {
                return nil
            }
            return continuation
        }
        armed?.resume()
    }
}

/// The stages of an `ObservationGate`.
private enum ObservationGateStage {
    /// Neither the continuation nor a change has arrived.
    case waiting
    /// The continuation waits for a change.
    case armed(CheckedContinuation<Void, Never>)
    /// A change or cancellation arrived; a later continuation resumes at once.
    case opened
}

/// Counts the observation callbacks of one tracked read: `track` registers it, and the model's next change of what the
/// read touched raises the count once (Observation calls back once per registration).
final class ObservedChanges: Sendable {
    /// The callbacks so far.
    private let callbacks = Mutex(0)

    /// The callbacks so far.
    var count: Int {
        callbacks.withLock { $0 }
    }

    /// Registers `read`; the next change of what it reads raises `count`.
    @MainActor
    func track<Value>(_ read: @MainActor () -> Value) {
        withObservationTracking {
            _ = read()
        } onChange: {
            self.callbacks.withLock { $0 += 1 }
        }
    }
}
