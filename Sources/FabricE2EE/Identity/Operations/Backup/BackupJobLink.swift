package import FabricAPI
package import FabricJSON
package import FabricStore

/// What the identity operations need from the backup jobs (EI 1.27; W8.3's `e2ee.readBackupVersion`,
/// `e2ee.backupUpload` and `e2ee.backupRestore`), declared here so the operations never call the jobs' code:
/// they record a version and ask for a restore through this contract inside their own transactions, and they
/// wait on the jobs' rows (`BackupProgressWaiting`).
///
/// FabricRuntime gives the conformance over W8.3's `backup_state` writer and restore starter; tests give a job
/// double that writes the rows the real jobs would.
///
/// ```swift
/// try backupJobs.adopt(created, in: &txn)           // backup_state: version, auth data, generation + 1
/// try backupJobs.startRestore(of: old, in: &txn)    // fresh restore_progress rows, e2ee.backupRestore marked
/// ```
package protocol BackupVersionRecording: Sendable {
    /// Records `version` as the one uploads go to: `backup_state` holds its version and auth data and the
    /// generation moves on by one, so every stored session becomes eligible for upload (EI 1.27, C72).
    func adopt(_ version: AdoptedBackupVersion, in txn: inout WriteTransaction) throws(StoreFailure)
    /// Starts a full restore of `version` afresh (`e2ee.backupRestore`, which needs the app): the rows of an earlier
    /// restore of it, finished or not, are replaced by a pending row for every room the store knows, so the restore
    /// fetches what the version holds now, including keys other devices uploaded after that earlier restore (C73).
    func startRestore(of version: BackupVersionID, in txn: inout WriteTransaction) throws(StoreFailure)
}

/// A backup version an operation adopts: the version and the auth data the server holds for it.
package struct AdoptedBackupVersion: Sendable, Equatable {
    /// The version.
    package let version: BackupVersionID
    /// Its auth data.
    package let authData: JSONObject

    /// A version from its parts.
    package init(version: BackupVersionID, authData: JSONObject) {
        self.version = version
        self.authData = authData
    }
}

/// Waits on the backup jobs' rows (EI 1.27 `resetBackup` steps 1 and 3), on the synced backup key (`enableBackup`
/// step 6) and on this device's key upload (the device signature, EI 1.12 `deviceKeysPublished`): readiness waits of
/// the operation's steps, which write nothing and are simply repeated by whichever owner resumes (backbone 4.4).
///
/// ```swift
/// let end = await progress.awaitRestore(of: old)              // .finished, .versionNotCurrent or .interrupted
/// let drain = await progress.awaitUploadDrain(to: new, own: device)   // .drained, .versionNotCurrent, .paused(_) or .interrupted
/// await progress.awaitSyncedBackupKeyChange(within: .seconds(2))   // sync stored another m.megolm_backup.v1, or 2 s passed
/// await progress.awaitDeviceKeyUpload()                       // the device keys are published, or no upload is left
/// ```
package protocol BackupProgressWaiting: Sendable {
    /// Returns once the full restore of `version` has no room left to fetch, or once the store no longer knows
    /// `version` as its current one (the restore job then never fetches its rooms again), naming which; a wait that
    /// ends without either (a failed read, cancellation) says so, and the step it guards reads the rows again.
    func awaitRestore(of version: BackupVersionID) async -> RestoreWaitEnd
    /// Returns once no stored Megolm session is waiting for upload to `version`, once the store no longer knows `version`
    /// as its current one, or once `e2ee.backupUpload` stopped uploading with sessions still waiting (the user turned
    /// backup off, or the version's trust does not allow uploads: `BackupUploadStanding` for `own`), naming which; nothing
    /// uploads those sessions to `version` then. A wait that ends without either (a failed read, cancellation) says so,
    /// and the step it guards reads the rows again.
    func awaitUploadDrain(to version: BackupVersionID, own: OwnDevice) async -> UploadWaitEnd
    /// Returns once sync stored an `m.megolm_backup.v1` other than the copy the store held when the wait began, or
    /// once `bound` passed: the pause between two reads of the document while a concurrent winner's key is awaited
    /// (EI 1.27 "Creating a version"). The bound keeps the reads going when sync is not running.
    func awaitSyncedBackupKeyChange(within bound: Duration) async
    /// Returns once no upload of this device's keys is in flight: `olm_account.device_keys_state` is `published` (the
    /// server confirmed the upload that carried them), no live `e2ee.uploadKeys` intent is left to publish them (it
    /// failed for good), or the store holds no Olm account. The waiting step then signs, or ends the operation: a
    /// device whose keys the server does not hold cannot be signed (EI 1.12).
    func awaitDeviceKeyUpload() async
    /// Returns after `duration` on the operation's clock: the pause before EI 1.28 step 3 reads the own keys again
    /// after a read that did not show the identity just uploaded.
    func pause(for duration: Duration) async
}

/// The restore and upload state as the jobs' rows show it, read on one snapshot.
package enum BackupProgressRows {
    /// How far the full restore of `version` got. The restore job restores only the version `backup_state` knows as
    /// current, so once the store records another version or none (another device replaced or deleted `version`, and a
    /// version read recorded that: the read every relaunch makes, or the one the upload job asks for after
    /// `M_WRONG_ROOM_KEYS_VERSION` or `M_NOT_FOUND`), its rows never move again, pending or not, and the answer is `versionNotCurrent`
    /// whatever they show. A wait that read pending rows of such a version would never end (`resetBackup` restoring
    /// first would hold the account-security lane for good).
    ///
    /// For the current version: finished when it has rows and none of them is still pending (`restore_progress.state`
    /// 1 pending, 2 done, 3 failed; EI 1.5). A restore starts with a pending row for every room the store knows, so a
    /// version without rows has not started while the store knows a room, and has finished when it knows none: the
    /// restart of a store without rooms seeds no row, and the restore job, finding no room to seed, fetches nothing. A
    /// wait that read it as not started would never end (`resetBackup` restoring first on an account with no rooms
    /// yet). A room the store learns of before the wait reads makes the job seed the version, and the wait then goes on
    /// until that room is fetched.
    package static func restoreProgress<Source: CryptoStateSource & ~Copyable>(of version: BackupVersionID, in source: borrowing Source)
        throws(StoreFailure) -> RestoreProgress
    {
        guard try isCurrent(version, in: source) else {
            return .versionNotCurrent
        }
        guard let counts = try source.query(RestoreCounts.ofVersion, version.rawValue).first, counts.total > 0 else {
            return try RestoreProgressStore.hasRoomsToSeed(in: source) ? .notStarted : .finished
        }
        return counts.pending == 0 ? .finished : .running(pendingRooms: counts.pending)
    }

    /// How far the upload of the stored sessions to `version` got (`resetBackup` step 8, EI 1.27). The upload job uploads
    /// only to the version `backup_state` knows as current, and only while `BackupUploadStanding` lets it: once the store
    /// records another version or none (another device replaced or deleted `version`, and a version read recorded that),
    /// the answer is `versionNotCurrent`; while sessions wait and the job is paused (the user turned backup off, the
    /// version must be read again after `M_WRONG_ROOM_KEYS_VERSION`, or its trust does not allow uploads), it is
    /// `paused` with the reason (after `M_WRONG_ROOM_KEYS_VERSION` or `M_NOT_FOUND`, the version must be read again).
    /// Either way the job changes no row of those sessions, so a wait that read them as waiting would never end
    /// (`resetBackup` would hold the account-security lane for good). A stored trust the job is about to
    /// rewrite still reads as `waiting`: the rewrite is a commit, after which the next read decides.
    package static func uploadDrain<Source: TrustSource & ~Copyable>(to version: BackupVersionID, own: OwnDevice, in source: borrowing Source)
        throws(StoreFailure) -> UploadDrain
    {
        guard try isCurrent(version, in: source) else {
            return .versionNotCurrent
        }
        let waiting = try eligibleSessions(in: source)
        guard waiting > 0 else {
            return .drained
        }
        switch try BackupUploadStanding.of(try BackupStateStore.current(in: source), own: own, in: source) {
        case .uploading, .trustToRefresh:
            return .waiting(sessions: waiting)
        case .paused(let pause):
            return .paused(pause)
        }
    }

    /// How many stored sessions wait for upload: `backed_up_gen IS NULL OR backed_up_gen < generation` (EI 1.27
    /// "What needs upload"); with no known version nothing waits.
    package static func eligibleSessions<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> Int64 {
        try source.query(EligibleCount.all, NoBindings()).first ?? 0
    }

    /// Whether `backup_state` knows `version` as the current version, the one the restore job restores and the upload
    /// job uploads to.
    package static func isCurrent<Source: CryptoStateSource & ~Copyable>(_ version: BackupVersionID, in source: borrowing Source)
        throws(StoreFailure) -> Bool
    {
        try source.query(CurrentVersionProbe.probe, version.rawValue).first ?? 0 > 0
    }

    /// How many stored sessions are known to be in `version` (EI 1.27, C73): while it is the current version, the
    /// sessions whose `backed_up_gen` is the current generation, which the upload job set after the server took them
    /// or the restore set when it stored them from that version. Another version holds none that this store knows of.
    package static func sessionsHeld<Source: CryptoStateSource & ~Copyable>(in version: BackupVersionID, in source: borrowing Source)
        throws(StoreFailure) -> Int64
    {
        try source.query(HeldInVersionCount.all, version.rawValue).first ?? 0
    }
}

/// How far a version's full restore got.
package enum RestoreProgress: Sendable, Equatable {
    /// No row exists for the version, and the store knows a room to restore.
    case notStarted
    /// Rooms are still pending.
    case running(pendingRooms: Int64)
    /// Every room is done or failed, or the store knows no room, so nothing is left to fetch.
    case finished
    /// The store no longer knows the version as its current one, so the restore job never fetches its rooms again.
    case versionNotCurrent

    /// How a wait on the restore ends here, or `nil` while the restore job still has rooms of the version to fetch.
    package var waitEnd: RestoreWaitEnd? {
        switch self {
        case .notStarted, .running: nil
        case .finished: .finished
        case .versionNotCurrent: .versionNotCurrent
        }
    }
}

/// How a wait on a version's full restore ended (`BackupProgressWaiting.awaitRestore(of:)`).
package enum RestoreWaitEnd: Sendable, Equatable {
    /// No room of the version is left to fetch.
    case finished
    /// The store no longer knows the version as its current one: nothing will fetch its rooms again, and the
    /// operation that waited goes on to the check that reads the server's version (`resetBackup` then ends
    /// `backupVersionChanged`).
    case versionNotCurrent
    /// The rows could not be read (the store is being retired) or the wait was cancelled; the step it guards reads
    /// them again in its own transaction and waits again while the restore runs.
    case interrupted
}

/// How far the upload of the stored sessions to one version got (`BackupProgressRows.uploadDrain(to:own:in:)`).
package enum UploadDrain: Sendable, Equatable {
    /// Sessions still wait, and the upload job uploads them to the version.
    case waiting(sessions: Int64)
    /// No session waits for upload to the version.
    case drained
    /// The store no longer knows the version as its current one, so nothing uploads to it any more.
    case versionNotCurrent
    /// Sessions wait, and the upload job uploads nothing, for this reason.
    case paused(BackupUploadPause)

    /// How a wait on the drain ends here, or `nil` while the upload job still uploads to the version.
    package var waitEnd: UploadWaitEnd? {
        switch self {
        case .waiting: nil
        case .drained: .drained
        case .versionNotCurrent: .versionNotCurrent
        case .paused(let pause): .paused(pause)
        }
    }
}

/// How a wait on the upload to a version ended (`BackupProgressWaiting.awaitUploadDrain(to:own:)`).
package enum UploadWaitEnd: Sendable, Equatable {
    /// No session waits for upload to the version.
    case drained
    /// The store no longer knows the version as its current one: `resetBackup` ends `backupVersionChanged`.
    case versionNotCurrent
    /// The upload job stopped with sessions waiting: `resetBackup` deletes the version when it is still current (backup
    /// turned off, or a trust that allows no upload) and ends `backupDisabled` when the user turned backup off,
    /// `backupVersionChanged` otherwise.
    case paused(BackupUploadPause)
    /// The rows could not be read (the store is being retired) or the wait was cancelled; the step it guards reads
    /// them again in its own transaction and waits again while sessions are uploaded.
    case interrupted
}

/// The total and pending rooms of one version's restore.
private struct RestoreCountRow: SQLRowDecodable, Sendable {
    /// Every room.
    let total: Int64
    /// Rooms still pending.
    let pending: Int64

    /// Decodes `total, pending`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        total = try row.int64(0)
        pending = try row.int64(1)
    }
}

/// Counts one version's restore rows.
private enum RestoreCounts: StoreQuery {
    /// By version.
    case ofVersion

    /// The version.
    typealias Bindings = String
    /// The counts.
    typealias Row = RestoreCountRow

    /// The SQL.
    var sql: StaticString {
        "SELECT count(*), coalesce(sum(state = 1), 0) FROM restore_progress WHERE version = ?1"
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Counts the sessions waiting for upload.
private enum EligibleCount: StoreQuery {
    /// Every eligible session.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT count(*) FROM inbound_megolm, backup_state
        WHERE backup_state.id = 1 AND backup_state.read_state = 2
          AND (inbound_megolm.backed_up_gen IS NULL OR inbound_megolm.backed_up_gen < backup_state.generation)
        """
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Whether `backup_state` names a version as current.
private enum CurrentVersionProbe: StoreQuery {
    /// The probe.
    case probe

    /// The version.
    typealias Bindings = String
    /// 1 when it is current.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT EXISTS (SELECT 1 FROM backup_state WHERE id = 1 AND read_state = 2 AND version = ?1)" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Counts the stored sessions known to be in the current version.
private enum HeldInVersionCount: StoreQuery {
    /// Every such session.
    case all

    /// The version.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT count(*) FROM inbound_megolm, backup_state
        WHERE backup_state.id = 1 AND backup_state.read_state = 2 AND backup_state.version = ?1
          AND inbound_megolm.backed_up_gen = backup_state.generation
        """
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
