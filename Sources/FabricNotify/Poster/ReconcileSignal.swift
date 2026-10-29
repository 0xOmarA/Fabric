internal import FabricCore
package import FabricStore
internal import Synchronization

/// The wakeup of a reconciler's loop: a generation counter that every trigger advances (a committed ledger change,
/// wake, activation, a presenter retry) and that the loop waits past.
///
/// A trigger that arrives while a pass runs advances the generation, so the loop's next wait returns at once and no
/// trigger is lost; triggers that arrive together cost one pass.
///
/// Committed ledger changes reach it through `absorb(_:)`, which takes the subscription's records and advances the
/// generation in one step under the signal's lock, and only when it took any: a wakeup the feed buffered for records
/// an earlier absorb already took costs no pass, and `isQuiet(since:absorbing:)` can tell a reconciler with nothing to
/// do from one whose commit the feed has delivered and the loop not yet heard of (PN 4.4 `reconciler` line, PN-S4).
///
/// The generation and its waiters are a `WakeSignal`, so the loop's wait for a trigger or its timed pass is one
/// `OpenedClock.wait(until:or:since:)`, a tracked wait (backbone 3.7, CR-W13-19); a lock of its own makes an absorb's
/// drain and advance one step for every reader of the generation.
///
/// ```swift
/// for await _ in subscription.wakeups { signal.absorb(subscription) }
/// ```
package final class ReconcileSignal: Sendable {
    /// The generation and its parked waiters.
    let wake = WakeSignal()
    /// Serialises an absorb's drain and advance with every read of the generation.
    private let absorbing = Mutex(())

    /// A signal at generation 0.
    package init() {}

    /// The current generation; never read between an absorb's drain and its advance.
    package var generation: Int {
        absorbing.withLock { _ in wake.generation }
    }

    /// Advances the generation and wakes every waiter.
    func notify() {
        wake.notify()
    }

    /// Takes the records `subscription` holds and advances the generation when there were any, as one step for every
    /// reader of the signal, so none sees the records gone and the generation not yet advanced.
    package func absorb(_ subscription: ChangeSubscription) {
        absorbing.withLock { _ in
            if !subscription.drain().isEmpty {
                wake.notify()
            }
        }
    }

    /// Whether nothing was signalled past `generation`: no trigger advanced it and `subscription` holds no record.
    /// Records it holds are absorbed here, as the feed's next wakeup would, so the answer for them is `false` whether
    /// or not the reconciler's feed task has run since they were delivered.
    package func isQuiet(since generation: Int, absorbing subscription: ChangeSubscription) -> Bool {
        absorb(subscription)
        return self.generation == generation
    }
}
