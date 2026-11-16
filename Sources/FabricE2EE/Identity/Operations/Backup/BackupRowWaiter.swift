package import FabricAPI
package import FabricCore
package import FabricStore
internal import FabricProtocol
internal import os

/// The production `BackupProgressWaiting`: re-reads the backup jobs' rows, or this device's key upload, on a
/// reader snapshot after every commit the owner's change feed publishes, and returns once the condition holds (EI 1.27,
/// 1.12; the jobs and `e2ee.uploadKeys` commit through the same writer, so each chunk and the upload's record or end
/// is a wakeup). The wait for a winner's backup key re-reads the synced `m.megolm_backup.v1` after every commit that
/// changed account data, bounded on the continuous clock.
///
/// Only a changed copy ends that wait early: sync commits other account data (`m.direct`, room tags, a re-upsert of
/// the same document) all the time, and a pause each such commit cut short would spend the operation's reads in a few
/// seconds instead of the 30 s `WinnerKeyWait` grants the winner.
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
    /// Told what every re-read during a backup-key pause decided, before the pause acts on it. A pause that keeps
    /// going changes nothing a caller can see, so this is how a test learns that a commit was weighed and did not end
    /// it; the production composition passes nothing.
    private let looks: @Sendable (SyncedBackupKeyLook) -> Void

    /// A waiter over `readers`, woken by `feed`, with bounds measured on `time`'s continuous clock; `looks` hears the
    /// verdict of every re-read of `m.megolm_backup.v1` while a pause runs.
    package init(
        readers: ReaderPool, feed: ChangeFeed, time: TimeSource,
        looks: @escaping @Sendable (SyncedBackupKeyLook) -> Void = { _ in }
    ) {
        self.readers = readers
        self.feed = feed
        self.time = time
        self.looks = looks
    }

    /// Returns once the full restore of `version` finished, or once the store no longer knows `version` as its current
    /// one: a version read that recorded another version or none is a commit like any chunk, so it wakes the wait, and
    /// the restore job never fetches the rooms of that version again.
    package func awaitRestore(of version: BackupVersionID) async -> RestoreWaitEnd {
        await wait { snapshot throws(StoreFailure) in
            try BackupProgressRows.restoreProgress(of: version, in: snapshot).waitEnd
        } ?? .interrupted
    }

    /// Returns once no session waits for upload to `version`, once the store no longer knows `version` as its current
    /// one, or once the upload job stopped uploading with sessions waiting. A version read, the preference sync records
    /// and a rewritten trust are commits like any chunk, so each wakes the wait; a paused job commits nothing more.
    package func awaitUploadDrain(to version: BackupVersionID, own: OwnDevice) async -> UploadWaitEnd {
        await wait { snapshot throws(StoreFailure) in
            try BackupProgressRows.uploadDrain(to: version, own: own, in: snapshot).waitEnd
        } ?? .interrupted
    }

    /// Returns once this device's keys are published, no live `e2ee.uploadKeys` intent is left to publish them, or the
    /// store holds no Olm account. The upload's record and its end commit through the same writer, so each is a
    /// wakeup.
    package func awaitDeviceKeyUpload() async {
        await wait { snapshot throws(StoreFailure) in
            switch try DeviceKeysUpload.standing(in: snapshot) {
            case .published, .stalled, .noAccount: ()
            case .inFlight: nil
            }
        }
    }

    /// Returns once a commit that changed account data left a synced `m.megolm_backup.v1` other than the one held
    /// when the wait began, or after `bound`. The subscription is taken before the first read, so a commit between
    /// the read and the wait still wakes it; a read that fails ends the wait, and the look that follows reads the
    /// server's copy anyway.
    package func awaitSyncedBackupKeyChange(within bound: Duration) async {
        let subscription = feed.subscribe([.accountData])
        let readers = self.readers
        let looks = self.looks
        let clock = OpenedClock.continuous(of: time)
        guard case .read(let start) = await Self.syncedBackupKey(in: readers) else {
            return
        }
        await withTrackedTaskGroup(in: time.activity, of: Void.self) { group in
            group.addTask("backupRows.syncedKey") {
                for await _ in subscription.wakeups {
                    _ = subscription.drain()
                    let look = SyncedBackupKeyLook(await Self.syncedBackupKey(in: readers), since: start)
                    looks(look)
                    guard case .unchanged = look else {
                        return
                    }
                }
            }
            group.addTask("backupRows.bound") { try? await clock.sleep(for: bound) }
            _ = await group.next()
            group.cancelAll()
        }
    }

    /// Sleeps `duration` on the continuous clock, as a tracked task of the clocks' activity so a test's clock sees the
    /// deadline; cancellation ends it early, and the step it guards reads again.
    package func pause(for duration: Duration) async {
        let clock = OpenedClock.continuous(of: time)
        await withTrackedTaskGroup(in: time.activity, of: Void.self) { group in
            group.addTask("identity.publicationPause") { try? await clock.sleep(for: duration) }
            _ = await group.next()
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
            Log.backup.error("the synced backup key could not be read: \(cases: error)")
            return .failed
        }
    }

    /// Waits until `condition` answers a value on a fresh snapshot, re-checking after every commit, and returns it;
    /// `nil` when a read failed, the feed ended or the task was cancelled first.
    @discardableResult
    private func wait<End: Sendable>(_ condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> End?) async
        -> End?
    {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while !Task.isCancelled {
            do {
                if let end = try await readers.read(condition).value {
                    return end
                }
            } catch {
                Log.backup.error("the rows an identity operation waits on could not be read: \(cases: error)")
                return nil
            }
            _ = subscription.drain()
            guard await wakeups.next() != nil else {
                return nil
            }
        }
        return nil
    }
}

/// What one re-read of the synced `m.megolm_backup.v1` during a pause decided: only a changed copy or a failed read
/// ends the pause before its bound, so commits that leave the document as it was do not spend the operation's reads.
package enum SyncedBackupKeyLook: Sendable, Hashable {
    /// The snapshot holds the copy the pause began with (another account-data type changed, or the same content was
    /// stored again): the pause keeps going.
    case unchanged
    /// The snapshot holds another copy: the pause ends so the operation reads the server's document again.
    case changed
    /// The snapshot could not be read (the store is being retired): the pause ends.
    case unreadable

    /// The verdict on `read`, against the copy `start` held when the pause began.
    fileprivate init(_ read: SyncedBackupKeyRead, since start: StoredDocument) {
        switch read {
        case .read(let now) where now == start: self = .unchanged
        case .read: self = .changed
        case .failed: self = .unreadable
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
