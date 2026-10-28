import Synchronization

/// One answer delivered once to one waiting task, by whichever of several sources gives it first: a dispatch thread's
/// result, a cancellation's fallback, a lookup's deadline. A callback that only gives (BB 6.4) never has to know
/// whether the task is already waiting, and a late answer is reported, so its owner can release what it holds.
package final class OneAnswer<Value: Sendable>: Sendable {
    /// Where the answer is.
    private let state = Mutex<State>(.waiting)

    /// The stages of an answer.
    private enum State {
        /// Nothing yet, and nobody waits.
        case waiting
        /// A task waits for the answer.
        case installed(CheckedContinuation<Value, Never>)
        /// The answer came before the task waited.
        case early(Value)
        /// Delivered.
        case done
    }

    /// An answer not given yet.
    package init() {}

    /// Suspends until the first answer; `start` runs once the waiting task is ready to be resumed, so whatever it
    /// starts may answer at once.
    package func wait(_ start: () -> Void) async -> Value {
        await withCheckedContinuation { continuation in
            install(continuation)
            start()
        }
    }

    /// Gives the answer; `true` when it is the first, `false` when an earlier answer already won and this one was
    /// dropped.
    @discardableResult
    package func give(_ value: Value) -> Bool {
        let outcome: GiveOutcome = state.withLock { state in
            switch state {
            case .waiting:
                state = .early(value)
                return .kept
            case .installed(let continuation):
                state = .done
                return .resume(continuation)
            case .early, .done:
                return .dropped
            }
        }
        switch outcome {
        case .kept:
            return true
        case .resume(let continuation):
            continuation.resume(returning: value)
            return true
        case .dropped:
            return false
        }
    }

    /// Installs the waiting task, resuming it at once when the answer is already there.
    private func install(_ continuation: CheckedContinuation<Value, Never>) {
        let early: Value? = state.withLock { state in
            guard case .early(let value) = state else {
                state = .installed(continuation)
                return nil
            }
            state = .done
            return value
        }
        if let early {
            continuation.resume(returning: early)
        }
    }

    /// What a give did.
    private enum GiveOutcome {
        /// Kept for the task that has not waited yet.
        case kept
        /// The waiting task is resumed with it.
        case resume(CheckedContinuation<Value, Never>)
        /// An earlier answer won.
        case dropped
    }
}
