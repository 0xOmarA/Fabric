internal import FabricCore
package import FabricStore

/// The owner's wait for a confirmed identity gate (EI 1.7): the gate half of `OutboundCustody`'s
/// `awaitOutboundAllowed`, which FabricRuntime composes with the custody mirror's state.
///
/// A readiness wait: it reads the gate on a snapshot, and while it is pending waits for the next commit that
/// marked `trust` (the gate's writes mark `trust` at `.account`), then reads again. It writes nothing and never
/// parks; whichever owner resumes a step simply waits again.
///
/// ```swift
/// let gate = IdentityGateObserver(readers: readers, feed: feed)
/// guard case .confirmed = try await gate.awaitConfirmed() else { return }
/// ```
package struct IdentityGateObserver: Sendable {
    /// Snapshots of the store.
    private let readers: ReaderPool
    /// The owner's change feed.
    private let feed: ChangeFeed

    /// An observer reading through `readers` and woken by `feed`.
    package init(readers: ReaderPool, feed: ChangeFeed) {
        self.readers = readers
        self.feed = feed
    }

    /// Returns once the gate is confirmed, or when the calling task is cancelled or the feed ends.
    package func awaitConfirmed() async throws(StoreFailure) -> GateWait {
        let subscription = feed.subscribe([.trust])
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while true {
            if case .confirmed = try await current() {
                return .confirmed
            }
            guard !Task.isCancelled, case .some = await wakeups.next() else {
                return .ended
            }
            _ = subscription.drain()
        }
    }

    /// The gate on a fresh snapshot.
    private func current() async throws(StoreFailure) -> IdentityGateState {
        try await readers.read { snapshot throws(StoreFailure) in
            switch try IdentityBindingStore.binding(in: snapshot) {
            case .bound(let binding): return binding.gate
            case .unbound: throw .constraint(ConstraintName(kind: .storeInvariant, detail: "identity_binding has no row"))
            }
        }.value
    }
}

/// How a wait for the gate ended.
package enum GateWait: Sendable, Equatable {
    /// The gate is confirmed: outbound crypto may run in this boot session.
    case confirmed
    /// The calling task was cancelled or the feed ended before the gate was confirmed; the caller issues
    /// nothing.
    case ended
}
