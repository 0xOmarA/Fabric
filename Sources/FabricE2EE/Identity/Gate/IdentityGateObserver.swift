package import FabricCore
package import FabricStore
internal import os

/// The owner's wait for a confirmed identity gate (EI 1.7): the gate half of `OutboundCustody`'s
/// `awaitOutboundAllowed`, which FabricRuntime composes with the custody mirror's state.
///
/// A readiness wait: it reads the gate on a snapshot, and while it is pending waits for the next commit that
/// marked `trust` (the gate's writes mark `trust` at `.account`), then reads again. Each round subscribes before it
/// reads, so a commit between the read and the wait wakes it. A read that fails (the store busy, an I/O error, the
/// sealing key unavailable, a corrupt or missing `identity_binding` row) is no answer: the wait reads again at the next
/// such commit or after a back-off on the continuous clock, whichever comes first (`firstRetry`, doubled after each
/// failure in a row, at most `longestRetry`). Outbound crypto therefore never runs on a gate nobody could read, and a
/// gate already confirmed that a failed read hid is found again without a commit. Only a confirmed gate or the calling
/// task's cancellation ends the wait. It writes nothing and never parks; whichever owner resumes a step simply waits
/// again.
///
/// ```swift
/// let gate = IdentityGateObserver(readers: readers, feed: feed, time: time)
/// guard case .confirmed = await gate.awaitConfirmed() else { return }
/// ```
package struct IdentityGateObserver: Sendable {
    /// The pause after a read that failed; each further failure in a row doubles it, up to `longestRetry`.
    package static let firstRetry = Duration.seconds(1)
    /// The longest pause between two reads that failed.
    package static let longestRetry = Duration.seconds(60)

    /// Reads the gate on a fresh snapshot.
    private let read: @Sendable () async throws(StoreFailure) -> IdentityGateState
    /// The owner's change feed.
    private let feed: ChangeFeed
    /// The clocks the back-off is measured on and the activity its race runs in.
    private let time: TimeSource

    /// An observer reading through `readers`, woken by `feed` and backing off on `time`'s continuous clock.
    package init(readers: ReaderPool, feed: ChangeFeed, time: TimeSource) {
        self.init(feed: feed, time: time) { () async throws(StoreFailure) -> IdentityGateState in
            try await Self.gate(in: readers)
        }
    }

    /// An observer reading the gate with `read`, woken by `feed` and backing off on `time`'s continuous clock: tests
    /// stand in a read that fails at an exact step.
    package init(feed: ChangeFeed, time: TimeSource, read: @escaping @Sendable () async throws(StoreFailure) -> IdentityGateState) {
        self.read = read
        self.feed = feed
        self.time = time
    }

    /// Returns `.confirmed` once a read finds the gate confirmed, or `.ended` once the calling task is cancelled.
    package func awaitConfirmed() async -> GateWait {
        let clock = OpenedClock.continuous(of: time)
        var failures = 0
        while true {
            let subscription = feed.subscribe([.trust])
            let retry: Duration?
            do {
                if case .confirmed = try await read() {
                    return .confirmed
                }
                failures = 0
                retry = nil
            } catch {
                Log.identity.error("the identity gate could not be read: \(String(describing: error), privacy: .public)")
                retry = Self.retry(afterFailures: failures)
                failures += 1
            }
            guard !Task.isCancelled else {
                return .ended
            }
            await Self.next(subscription, orAfter: retry, on: clock, in: time.activity)
            guard !Task.isCancelled else {
                return .ended
            }
        }
    }

    /// The gate on a fresh snapshot of `readers`; a store whose binding row is missing throws `constraint`.
    package static func gate(in readers: ReaderPool) async throws(StoreFailure) -> IdentityGateState {
        try await readers.read { snapshot throws(StoreFailure) in
            switch try IdentityBindingStore.binding(in: snapshot) {
            case .bound(let binding): return binding.gate
            case .unbound: throw .constraint(ConstraintName(kind: .storeInvariant, detail: "identity_binding has no row"))
            }
        }.value
    }

    /// The pause after the read that failed with `failures` failures in a row before it.
    private static func retry(afterFailures failures: Int) -> Duration {
        min(firstRetry * (1 << min(failures, 6)), longestRetry)
    }

    /// Returns at the next commit `subscription` hears (at once when one came since it subscribed), after `retry`
    /// when there is one, or when the calling task is cancelled. Racing the wakeups ends `subscription`'s stream, so
    /// each round of `awaitConfirmed()` subscribes anew.
    private static func next(_ subscription: ChangeSubscription, orAfter retry: Duration?, on clock: OpenedClock, in activity: Activity) async {
        guard let retry else {
            var wakeups = subscription.wakeups.makeAsyncIterator()
            _ = await wakeups.next()
            return
        }
        await withTrackedTaskGroup(in: activity, of: Void.self) { group in
            group.addTask("identityGate.trustCommit") {
                var wakeups = subscription.wakeups.makeAsyncIterator()
                _ = await wakeups.next()
            }
            group.addTask("identityGate.retry") { try? await clock.sleep(for: retry) }
            _ = await group.next()
            group.cancelAll()
        }
    }
}

/// How a wait for the gate ended.
package enum GateWait: Sendable, Equatable {
    /// The gate is confirmed: outbound crypto may run in this boot session.
    case confirmed
    /// The calling task was cancelled before the gate was confirmed; the caller issues nothing.
    case ended
}
