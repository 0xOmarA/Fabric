internal import FabricCore
package import FabricPresentation
internal import SwiftUI

/// The base of every form model: one observed `state` value that the view renders and that only the model's own
/// methods change, so a form is always in exactly one named state (no pair of flags that can disagree).
///
/// SwiftUI tracks `state` through the Observation registrar, so a view that reads it in `body` redraws when a
/// model moves; the module has no macro plug-in under the command-line tools, which is why the registrar is used
/// directly instead of `@Observable`. Moving to an equal state is a no-op and notifies nobody.
///
/// A model registers its finite work (`settles(on:)`: its attempt runners, the task roots of its operations) so that
/// `settled()` returns once all of it has ended (backbone 3.7, CR-W13-41): a test acts, awaits `settled()` and asserts,
/// and a wrong state fails at once instead of at a time limit. Deadlines are not registered: they end when the clock
/// passes them.
///
/// ```swift
/// final class ExampleModel: StateModel<ExampleState> {
///     private let runner: AttemptRunner<Outcome>
///     init(time: TimeSource) {
///         runner = AttemptRunner(time: time)
///         super.init(.idle)
///         settles(on: runner)
///     }
///     func start() { move(to: .working) }
/// }
/// ```
package class StateModel<State: Equatable>: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The current state.
    private var stored: State
    /// The work `settled()` waits for, in registration order.
    private var settling: [SettleHook] = []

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
    ///
    /// The wait is tracked (backbone 3.7): the move that ends it is made by the model's own tasks or by the driver, and
    /// the resumer counts a tracked waiter busy again before it runs; the first of the observation callback and the
    /// already-moved check wins.
    package final func change(from seen: State) async {
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            let current = withObservationTracking {
                state
            } onChange: {
                resumer.resume(returning: ())
            }
            if current != seen {
                resumer.resume(returning: ())
            }
        }
    }

    /// Registers `runner`: `settled()` waits until no operation of it runs (its deadline is not waited for).
    package final func settles<Value>(on runner: AttemptRunner<Value>) {
        settling.append(SettleHook(isSettled: { runner.isSettled }, wait: { await runner.operationSettled() }))
    }

    /// Registers `tasks`: `settled()` waits until every task of it has returned. Only a root of finite work may be
    /// registered; a listener that runs for the model's life would keep `settled()` from returning.
    package final func settles(on tasks: ModelTasks) {
        settling.append(SettleHook(isSettled: { tasks.count == 0 }, wait: { await tasks.settled() }))
    }

    /// Registers `model`, a form inside this one (the invite form's people suggestions): `settled()` waits for its work
    /// too.
    package final func settles<Other>(on model: StateModel<Other>) {
        settling.append(SettleHook(isSettled: { model.isSettled }, wait: { await model.settled() }))
    }

    /// Whether every registered piece of work has ended now.
    package final var isSettled: Bool {
        settling.allSatisfy { $0.isSettled() }
    }

    /// Returns once every registered piece of work has ended, re-checking all of them after each wait because work
    /// that ends may start more; returns at once when nothing runs. A model with nothing registered is always settled.
    package final func settled() async {
        while let busy = settling.first(where: { !$0.isSettled() }) {
            await busy.wait()
            if Task.isCancelled {
                return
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

/// One piece of work a `StateModel` settles on.
private struct SettleHook {
    /// Whether the work has ended now.
    let isSettled: @MainActor () -> Bool
    /// Returns once the work has ended.
    let wait: @MainActor () async -> Void
}
