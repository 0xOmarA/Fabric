import Observation
import Synchronization

/// Returns what `read` gives once it gives something, woken by the observed model's own change callbacks instead of
/// polling against a clock (the 2026-10-27 test rules): a test of a main-actor model over a real server waits for the
/// model to move, however long the server takes, and the suite's time limit is the only bound. Cancellation (that limit
/// running out) ends the wait with `CancellationError`.
///
/// The read and the registration of its observation happen on the main actor with no suspension between them, so a
/// change cannot slip in unobserved.
///
/// ```swift
/// let shown = try await observedValue { model.state.peek?.events }
/// ```
@MainActor
func observedValue<Value>(_ read: @MainActor () -> Value?) async throws -> Value {
    while true {
        try Task.checkCancellation()
        if let value = read() {
            return value
        }
        let gate = ChangeGate()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                gate.arm(continuation)
                withObservationTracking {
                    _ = read()
                } onChange: {
                    gate.open()
                }
            }
        } onCancel: {
            gate.open()
        }
    }
}

/// One wait for a change: opened by the observation callback or by cancellation, whichever comes first, and before or
/// after the waiting continuation is armed; the continuation is resumed exactly once.
private final class ChangeGate: Sendable {
    /// Where the wait stands.
    private let stage = Mutex(ChangeGateStage.waiting)

    /// Hands in the continuation to resume, resuming it at once when the gate opened already.
    func arm(_ continuation: CheckedContinuation<Void, Never>) {
        let resumeNow = stage.withLock { stage -> Bool in
            switch stage {
            case .waiting:
                stage = .armed(continuation)
                return false
            case .armed, .opened:
                return true
            }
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

/// The stages of a `ChangeGate`.
private enum ChangeGateStage {
    /// Neither the continuation nor a change has arrived.
    case waiting
    /// The continuation waits for a change.
    case armed(CheckedContinuation<Void, Never>)
    /// A change or cancellation arrived; any later continuation resumes at once.
    case opened
}
