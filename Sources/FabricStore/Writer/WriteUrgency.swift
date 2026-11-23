internal import FabricCore
internal import Synchronization

/// Lets the store's live work go before background history at the one writer (owner 2026-11-22: a live message must
/// not wait behind the history sync). The writer runs its transactions in arrival order, so while the history sync keeps
/// pages in flight, a batch of the live `/sync` stream or a person's send (a command's import) could find several history
/// page commits queued ahead of it. Such a commit announces itself here before it waits for the writer (`begin()`,
/// ended by `UrgentWrite.end()` after its commit), and a background history page waits in `yield()` until none is
/// announced before it asks for the writer. So live work waits at most for the one history commit already running.
///
/// `yield()` is a tracked wait (backbone 3.7): a manual clock sees a waiting page as idle.
///
/// ```swift
/// let urgent = writer.urgency.begin()
/// defer { urgent.end() }
/// _ = try await writer.write(.syncBatch(...), context: context) { txn in ... }
/// // and on the history side, before its commit:
/// await writer.urgency.yield()
/// ```
package final class WriteUrgency: Sendable {
    /// Live commits announced and not ended.
    private let announced = Mutex(0)
    /// Moves when the last announced commit ends.
    private let quiet = WakeSignal()

    /// No commit announced.
    package init() {}

    /// Live commits announced now (tests).
    package var count: Int {
        announced.withLock { $0 }
    }

    /// Announces a live commit until the returned token ends.
    package func begin() -> UrgentWrite {
        announced.withLock { $0 += 1 }
        return UrgentWrite(urgency: self)
    }

    /// Returns once no live commit is announced, or the calling task is cancelled.
    package func yield() async {
        while true {
            let generation = quiet.generation
            if announced.withLock({ $0 }) == 0 || Task.isCancelled {
                return
            }
            await quiet.wait(since: generation)
        }
    }

    /// Ends one announced commit; wakes the waiting history once none is left.
    fileprivate func end() {
        let left = announced.withLock { count -> Int in
            count = max(count - 1, 0)
            return count
        }
        if left == 0 {
            quiet.notify()
        }
    }
}

/// One announced live commit; `end()` it once, after the commit.
package struct UrgentWrite: Sendable {
    /// The gate.
    fileprivate let urgency: WriteUrgency

    /// Ends the announcement.
    package func end() {
        urgency.end()
    }
}
