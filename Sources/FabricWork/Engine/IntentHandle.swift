package import FabricStore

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
