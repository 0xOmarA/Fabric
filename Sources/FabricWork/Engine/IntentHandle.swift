internal import FabricCore
package import FabricStore
internal import Synchronization

/// A way to wait for one intent to settle (backbone 4.4): `outcome()` resolves when the intent reaches a
/// terminal state or parks. It is how dependent work in the caller waits until the store shows an effect
/// (C35, C50).
///
/// ```swift
/// let outcome = await engine.handle(for: intentID).outcome()
/// ```
package struct IntentHandle: Sendable {
    /// The intent.
    package let id: IntentID
    /// The engine that resolves it.
    let engine: IntentEngine

    /// Waits until the intent succeeds, fails, parks, is cancelled or is gone, or the engine stops.
    package func outcome() async -> IntentOutcome {
        await engine.awaitOutcome(of: id)
    }
}

/// A wait for one intent's outcome that the engine registered before `IntentEngine.watch(_:)` returned (backbone 4.4,
/// 3.7): the outcome is kept from the moment the intent settles, so the caller may act first and await afterwards.
///
/// ```swift
/// let watch = await engine.watch(id)
/// _ = try await engine.cancel(id)
/// #expect(await watch.outcome() == .cancelled)
/// ```
package struct IntentWatch: Sendable {
    /// The intent.
    package let id: IntentID
    /// Where the engine puts the outcome.
    private let slot: OutcomeSlot

    /// A watch of `id` over a registered slot.
    init(id: IntentID, slot: OutcomeSlot) {
        self.id = id
        self.slot = slot
    }

    /// The outcome, at once when the intent has settled, otherwise when it settles or the engine stops. The wait is a
    /// tracked wait.
    package func outcome() async -> IntentOutcome {
        await slot.value()
    }

    /// The outcome when the intent has settled, without waiting.
    package var settled: IntentOutcome? {
        slot.current
    }
}

/// One registered wait for an outcome: resolved once by the engine, read by any number of waiters.
final class OutcomeSlot: Sendable {
    /// Where the wait stands.
    private let state = Mutex(OutcomeSlotState.pending([]))

    /// An unresolved slot.
    init() {}

    /// The outcome once resolved.
    var current: IntentOutcome? {
        state.withLock { state in
            guard case .resolved(let outcome) = state else {
                return nil
            }
            return outcome
        }
    }

    /// Resolves the slot with `outcome` and wakes its waiters; a second resolution changes nothing.
    func resolve(_ outcome: IntentOutcome) {
        let waiting = state.withLock { state -> [TrackedResumer<IntentOutcome, Never>] in
            guard case .pending(let waiting) = state else {
                return []
            }
            state = .resolved(outcome)
            return waiting
        }
        waiting.forEach { $0.resume(returning: outcome) }
    }

    /// The outcome, waiting at a tracked wait until the slot is resolved.
    func value() async -> IntentOutcome {
        await TrackedContinuation.wait { (resumer: TrackedResumer<IntentOutcome, Never>) in
            let resolved = state.withLock { state -> IntentOutcome? in
                switch state {
                case .pending(let waiting):
                    state = .pending(waiting + [resumer])
                    return nil
                case .resolved(let outcome):
                    return outcome
                }
            }
            if let resolved {
                resumer.resume(returning: resolved)
            }
        }
    }
}

/// Where an `OutcomeSlot` stands.
private enum OutcomeSlotState: Sendable {
    /// Not settled; these waiters wait.
    case pending([TrackedResumer<IntentOutcome, Never>])
    /// Settled with this outcome.
    case resolved(IntentOutcome)
}

/// How an intent settled, as a handle reports it.
package enum IntentOutcome: Sendable, Equatable {
    /// The intent succeeded.
    case succeeded
    /// The intent waits for the user or for repair.
    case parked(ParkReason)
    /// The intent failed for good.
    case failed(TerminalReason)
    /// The intent was cancelled.
    case cancelled
    /// The intent has no row although it was imported or seen: it settled before the handle asked (a
    /// succeeded row is deleted in its recording transaction), so the caller reads the effect from the store.
    case removed
    /// The engine stopped (ownership lost or the task cancelled) before the intent settled.
    case engineStopped
}
