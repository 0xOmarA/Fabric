import FabricCore
import FabricStore
import FabricWork
import Synchronization

/// Work conditions a test switches: the path, the credential generation and system wakes.
///
/// Every engine that listens gets its own event stream, so an engine restarted in one test keeps receiving
/// events after the previous one's stream ended with its task. The engine's wait for an event is a tracked wait.
final class TestConditions: WorkConditions {
    /// The current values.
    private let state: Mutex<WorkConditionSnapshot>
    /// Every listener's stream.
    private let listeners = TrackedFanOut<WorkConditionEvent>(buffering: .unbounded)

    /// Conditions starting with `path` and credential epoch 1.
    init(path: PathStatus = .satisfied) {
        state = Mutex(WorkConditionSnapshot(path: path, credentials: CredentialEpoch(1)))
    }

    /// The conditions now.
    func current() -> WorkConditionSnapshot {
        state.withLock { $0 }
    }

    /// A new stream of changes for one listener.
    func events() -> TrackedStream<WorkConditionEvent> {
        listeners.subscribe()
    }

    /// Sets the path and tells every listener.
    func setPath(_ path: PathStatus) {
        state.withLock { $0 = WorkConditionSnapshot(path: path, credentials: $0.credentials) }
        listeners.publish(.path(path))
    }

    /// Reports a wake from sleep.
    func wake() {
        listeners.publish(.wake)
    }

    /// Reports a change of the satisfied path's primary interface (a VPN connected, Wi-Fi to Ethernet).
    func networkChanged() {
        listeners.publish(.networkChanged)
    }

    /// Asks for intent `id` now, as a press that waits for it does.
    func retryNow(_ id: IntentID) {
        listeners.publish(.retryNow(id))
    }

    /// Moves to the next credential generation.
    func renewCredentials() {
        let epoch = state.withLock { snapshot in
            let next = CredentialEpoch(snapshot.credentials.value + 1)
            snapshot = WorkConditionSnapshot(path: snapshot.path, credentials: next)
            return next
        }
        listeners.publish(.credentials(epoch))
    }
}
