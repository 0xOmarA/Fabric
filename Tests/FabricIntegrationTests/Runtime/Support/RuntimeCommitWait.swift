import FabricCore
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestStore
import FabricTestTime

extension RuntimeScenario {
    /// The first non-nil result of `read`, called now and after each commit of `owner`'s store, as a pending wait
    /// named `what` (docs/TESTING.md 2 "Waiting"): no deadline and no polling. It fails at once with
    /// `RuntimeCommitWaitError.idle` when the scenario's work went idle (no tracked task busy, none waiting on the
    /// server) and one more read still finds nothing, so a commit that never comes fails the test instead of hanging it.
    func untilCommitted<Value: Sendable>(
        _ what: String, in owner: AccountRuntime, _ read: @escaping @Sendable () async throws(StoreFailure) -> Value?
    ) async throws -> Value {
        do {
            return try await PendingWaits.shared.awaiting(what) { () async throws(CommitWaitFailure<StoreFailure>) -> Value in
                try await CommitWait.until(feed: owner.feed, idle: clocks.activity, read)
            }
        } catch .idle {
            throw RuntimeCommitWaitError.idle(what, clocks: clocks.report.description)
        } catch .read(let failure) {
            throw failure
        } catch {
            throw RuntimeCommitWaitError.stoppedWaiting(what)
        }
    }

    /// `untilCommitted(_:in:_:)` over a fresh snapshot of `owner`'s store at each read.
    func untilStored<Value: Sendable>(
        _ what: String, in owner: AccountRuntime, _ read: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value?
    ) async throws -> Value {
        let readers = owner.readers
        return try await untilCommitted(what, in: owner) { () async throws(StoreFailure) -> Value? in
            try await readers.read(read).value
        }
    }
}

/// Why a commit wait of a runtime scenario could not go on.
enum RuntimeCommitWaitError: Error {
    /// The wait ended (its task cancelled or the feed closed) before it found what it waited for.
    case stoppedWaiting(String)
    /// The work went idle before the wait found what it waited for; `clocks` is what the scenario's clocks held then.
    case idle(String, clocks: String)
}
