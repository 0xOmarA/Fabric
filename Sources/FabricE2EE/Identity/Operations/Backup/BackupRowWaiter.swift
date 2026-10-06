package import FabricAPI
package import FabricStore
internal import FabricCore
internal import os

/// The production `BackupProgressWaiting`: re-reads the backup jobs' rows on a reader snapshot after every
/// commit the owner's change feed publishes, and returns once the condition holds (EI 1.27; the jobs commit their
/// chunks through the same writer, so each chunk is a wakeup).
///
/// The subscription is taken before the first read, so a commit between the read and the wait still wakes it.
/// A read that fails (the store is being retired) ends the wait; the step it guards then runs, finds its
/// condition unmet in its own transaction and waits again, so nothing proceeds on a failed read.
///
/// ```swift
/// let waiter = BackupRowWaiter(readers: store.readers, feed: store.feed)
/// try kinds.register(IdentityOperationsKind(context: context, progress: waiter))
/// ```
package struct BackupRowWaiter: BackupProgressWaiting {
    /// Reader snapshots of the account store.
    private let readers: ReaderPool
    /// The owner's change feed.
    private let feed: ChangeFeed

    /// A waiter over `readers`, woken by `feed`.
    package init(readers: ReaderPool, feed: ChangeFeed) {
        self.readers = readers
        self.feed = feed
    }

    /// Returns once the full restore of `version` finished.
    package func awaitRestore(of version: BackupVersionID) async {
        await wait { snapshot throws(StoreFailure) in
            try BackupProgressRows.restoreFinished(of: version, in: snapshot) == .finished
        }
    }

    /// Returns once no session waits for upload.
    package func awaitUploadDrained() async {
        await wait { snapshot throws(StoreFailure) in
            try BackupProgressRows.eligibleSessions(in: snapshot) == 0
        }
    }

    /// Waits until `condition` holds on a fresh snapshot, re-checking after every commit.
    private func wait(_ condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool) async {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while !Task.isCancelled {
            do {
                if try await readers.read(condition).value {
                    return
                }
            } catch {
                Log.backup.error("backup progress could not be read: \(String(describing: error), privacy: .public)")
                return
            }
            _ = subscription.drain()
            guard await wakeups.next() != nil else {
                return
            }
        }
    }
}
