import FabricWork
import Synchronization

/// Work conditions a test switches: the path, the credential generation and system wakes.
///
/// Every engine that listens gets its own event stream, so an engine restarted in one test keeps receiving
/// events after the previous one's stream ended with its task.
final class TestConditions: WorkConditions {
    /// The current values and the listeners.
    private let state: Mutex<ConditionsState>

    /// Conditions starting with `path` and credential epoch 1.
    init(path: PathStatus = .satisfied) {
        state = Mutex(ConditionsState(snapshot: WorkConditionSnapshot(path: path, credentials: CredentialEpoch(1))))
    }

    /// The conditions now.
    func current() -> WorkConditionSnapshot {
        state.withLock { $0.snapshot }
    }

    /// A new stream of changes for one listener.
    func events() -> AsyncStream<WorkConditionEvent> {
        let (stream, continuation) = AsyncStream<WorkConditionEvent>.makeStream()
        state.withLock { $0.listeners.append(continuation) }
        return stream
    }

    /// Sets the path and tells every listener.
    func setPath(_ path: PathStatus) {
        let listeners = state.withLock { state in
            state.snapshot = WorkConditionSnapshot(path: path, credentials: state.snapshot.credentials)
            return state.listeners
        }
        listeners.forEach { $0.yield(.path(path)) }
    }

    /// Reports a wake from sleep.
    func wake() {
        state.withLock { $0.listeners }.forEach { $0.yield(.wake) }
    }

    /// Moves to the next credential generation.
    func renewCredentials() {
        let (listeners, epoch) = state.withLock { state in
            let next = CredentialEpoch(state.snapshot.credentials.value + 1)
            state.snapshot = WorkConditionSnapshot(path: state.snapshot.path, credentials: next)
            return (state.listeners, next)
        }
        listeners.forEach { $0.yield(.credentials(epoch)) }
    }
}

/// The mutable state of test conditions.
private struct ConditionsState {
    /// The current values.
    var snapshot: WorkConditionSnapshot
    /// Every listener's continuation.
    var listeners: [AsyncStream<WorkConditionEvent>.Continuation] = []
}
