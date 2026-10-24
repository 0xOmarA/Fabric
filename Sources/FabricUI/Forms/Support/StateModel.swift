internal import SwiftUI
internal import Synchronization

/// The base of every form model: one observed `state` value that the view renders and that only the model's own
/// methods change, so a form is always in exactly one named state (no pair of flags that can disagree).
///
/// SwiftUI tracks `state` through the Observation registrar, so a view that reads it in `body` redraws when a
/// model moves; the module has no macro plug-in under the command-line tools, which is why the registrar is used
/// directly instead of `@Observable`. Moving to an equal state is a no-op and notifies nobody.
///
/// ```swift
/// final class ExampleModel: StateModel<ExampleState> {
///     func start() { move(to: .working) }
/// }
/// ```
package class StateModel<State: Equatable>: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The current state.
    private var stored: State

    /// A model starting in `initial`.
    package init(_ initial: State) {
        stored = initial
    }

    /// The state the form shows.
    package final var state: State {
        registrar.access(self, keyPath: \.state)
        return stored
    }

    /// Returns once `state` is no longer `seen`: at once when it moved already, otherwise at its next move. A driver
    /// without a view (the test host's `signIn` line) waits for a form's tasks this way instead of polling.
    package final func change(from seen: State) async {
        let resumed = Mutex(false)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resume: @Sendable () -> Void = {
                let first = resumed.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first {
                    continuation.resume()
                }
            }
            let current = withObservationTracking {
                state
            } onChange: {
                resume()
            }
            if current != seen {
                resume()
            }
        }
    }

    /// Moves to `next`, notifying observers only when it differs from the current state.
    package final func move(to next: State) {
        guard next != stored else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.state) {
            stored = next
        }
    }
}
