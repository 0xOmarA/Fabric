package import FabricAPI
package import FabricCore
package import FabricStore
internal import FabricProtocol
internal import os

/// The production `BackupProgressWaiting`: re-reads the backup jobs' rows on a reader snapshot after every
/// commit the owner's change feed publishes, and returns once the condition holds (EI 1.27; the jobs commit their
/// chunks through the same writer, so each chunk is a wakeup). The wait for a winner's backup key re-reads the
/// synced `m.megolm_backup.v1` after every commit that changed account data, bounded on the continuous clock.
///
/// The subscription is taken before the first read, so a commit between the read and the wait still wakes it.
/// A read that fails (the store is being retired) ends the wait; the step it guards then runs, finds its
/// condition unmet in its own transaction and waits again, so nothing proceeds on a failed read.
///
/// ```swift
/// let waiter = BackupRowWaiter(readers: store.readers, feed: store.feed, time: lease.time)
/// try kinds.register(IdentityOperationsKind(context: context, progress: waiter))
/// ```
package struct BackupRowWaiter: BackupProgressWaiting {
    /// Reader snapshots of the account store.
    private let readers: ReaderPool
    /// The owner's change feed.
    private let feed: ChangeFeed
    /// The clocks the bounded waits are measured on.
    private let time: TimeSource

    /// A waiter over `readers`, woken by `feed`, with bounds measured on `time`'s continuous clock.
    package init(readers: ReaderPool, feed: ChangeFeed, time: TimeSource) {
        self.readers = readers
        self.feed = feed
        self.time = time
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

    /// Returns once a commit that changed account data left a synced `m.megolm_backup.v1` other than the one held
    /// when the wait began, or after `bound`. The subscription is taken before the first read, so a commit between
    /// the read and the wait still wakes it; a read that fails ends the wait, and the look that follows reads the
    /// server's copy anyway.
    package func awaitSyncedBackupKeyChange(within bound: Duration) async {
        let subscription = feed.subscribe([.accountData])
        let readers = self.readers
        let clock = time.continuous
        guard case .read(let start) = await Self.syncedBackupKey(in: readers) else {
            return
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in subscription.wakeups {
                    _ = subscription.drain()
                    guard case .read(let now) = await Self.syncedBackupKey(in: readers), now == start else {
                        return
                    }
                }
            }
            group.addTask { try? await clock.sleep(for: bound) }
            _ = await group.next()
            group.cancelAll()
        }
    }

    /// The synced `m.megolm_backup.v1` on a fresh snapshot.
    private static func syncedBackupKey(in readers: ReaderPool) async -> SyncedBackupKeyRead {
        do {
            let stored = try await readers.read { snapshot throws(StoreFailure) in
                try SecretStorageReading.stored(SecretName.megolmBackupV1.wireValue, in: snapshot)
            }
            return .read(stored.value)
        } catch {
            Log.backup.error("the synced backup key could not be read: \(String(describing: error), privacy: .public)")
            return .failed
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

/// One read of the synced `m.megolm_backup.v1`.
private enum SyncedBackupKeyRead: Sendable {
    /// The document as the snapshot held it.
    case read(StoredDocument)
    /// The snapshot could not be read (the store is being retired).
    case failed
}
