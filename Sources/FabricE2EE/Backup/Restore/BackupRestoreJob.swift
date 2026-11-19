package import FabricAPI
package import FabricCore
package import FabricCrypto
internal import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// `e2ee.backupRestore` (EI 1.27, 1.34; backup report mode 4): the full download of the current backup version.
///
/// It starts by itself on every path that yields a trusted backup key (recovery key, secret storage unlock,
/// secret sharing after verification): as soon as a key that opens the current version is held and no restore
/// against that version exists, a chunk creates a pending `restore_progress` row for every room the store
/// knows. Then each chunk takes the pending room with the newest activity, fetches it with
/// `GET /room_keys/keys/{roomId}`, decrypts and validates every session independently off the writer
/// (`imported`, `skippedWorseCopy` or `failed(BackupImportFailure)`), and merges up to 250 copies per transaction
/// through the inbound merge (EI 1.21), so their waiting events decrypt within the transaction's budget. A
/// room's sessions wait in memory until a transaction has merged them (one that fails leaves them for the next
/// chunk); a killed restore fetches that room again and resumes at the first room not done. Counts are persisted
/// per room; a refused copy shows on the events waiting for it as `backupCopyUnusable`, and when a room is done
/// its events still awaiting the backup are classified again, a hundred per transaction: a chunk takes the next
/// hundred of any room or session left with more (`BackupReclassification.continueFollowUp`) before anything else,
/// whatever the backup's state, since those events show "Restoring from backup" until it does.
///
/// It runs only in the app (`appOnly`). Copies it stores are marked as held by the version they came from, so
/// the upload job never sends them back.
///
/// ```swift
/// try jobs.register(BackupRestoreJob(device: own, sender: coordinator, decryption: ingest.decryption, creator: creator))
/// ```
package struct BackupRestoreJob: DeferredJob {
    /// `e2ee.backupRestore`.
    package static let name = JobName("e2ee.backupRestore")
    /// The app only.
    package static let drainPolicy = DrainPolicy.appOnly
    /// Level 4: background maintenance.
    package static let priority = JobPriority.normal
    /// This device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The inbound merge and late keys.
    private let decryption: DecryptionService
    /// Creates the version read after a wrong-version answer.
    private let reads: BackupVersionReads
    /// Decrypted copies of the room in progress that did not fit in one transaction.
    private let held = RestoreHeldCopies()
    /// How many copies one transaction merges.
    package let limits: BackupRestoreLimits

    /// A job restoring for `device` through `sender`, merging through `decryption` `limits.sessionsPerCommit` copies
    /// per transaction; `creator`'s registry holds `ReadBackupVersionKind`.
    package init(
        device: OwnDevice, sender: any RequestSender, decryption: DecryptionService, creator: IntentCreator,
        limits: BackupRestoreLimits = .standard
    ) {
        self.device = device
        self.sender = sender
        self.decryption = decryption
        reads = BackupVersionReads(creator: creator)
        self.limits = limits
    }

    /// The next chunk: seeding the rooms, or the pending room with the newest activity. Held copies of rooms
    /// the snapshot no longer shows pending for the current version are dropped first.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<BackupRestorePlan> {
        if try BackupReclassification.hasFollowUp(in: snapshot) {
            return .chunk(.reclassify)
        }
        let state = try BackupStateStore.current(in: snapshot)
        guard let version = state.known, state.trust != .notApplicable, let key = try BackupKeys.openingKey(for: version, in: snapshot) else {
            held.retain([])
            return .drained
        }
        try releaseSettledRooms(of: version.version, in: snapshot)
        guard try RestoreProgressStore.isSeeded(version.version, in: snapshot) else {
            // A store that knows no room has nothing to seed: a seed would write no row, the version would still read
            // as not seeded, and every pass would seed again without end. The first room the store learns of makes
            // the next plan seed.
            guard try RestoreProgressStore.hasRoomsToSeed(in: snapshot) else {
                return .drained
            }
            return .chunk(.seed(version.version))
        }
        guard let room = try RestoreProgressStore.nextPending(version.version, in: snapshot) else {
            return .drained
        }
        return .chunk(.room(RestoreRoomPlan(version: version.version, generation: state.generation, room: room, key: key)))
    }

    /// Fetches and decrypts the room, or looks at the copies left from its last chunk. Every fetched copy is
    /// held, the ones this chunk merges included: `commit` records them as merged, and the room's next chunk
    /// drops them only when its snapshot shows that commit's counts, so a transaction that rolled back leaves
    /// them for the next chunk.
    package func compute(_ plan: BackupRestorePlan) async throws(JobFailure) -> BackupRestoreOutput {
        switch plan {
        case .reclassify:
            return .reclassify
        case .seed(let version):
            return .seed(version)
        case .room(let room):
            if let left = held.next(room.version, room.room.room, progress: room.room.counts, limit: limits.sessionsPerCommit) {
                return .room(RestoreRoomBatch(plan: room, sessions: left.taken, position: left.position))
            }
            let fetched: [RestoredSession]
            switch try await fetch(room) {
            case .sessions(let sessions): fetched = sessions
            case .refused: return .roomRefused(room)
            case .wrongVersion: return .wrongVersion(room.version)
            }
            held.store(fetched, for: room.version, room.room.room)
            let position: BatchPosition = fetched.count <= limits.sessionsPerCommit ? .last : .more
            return .room(RestoreRoomBatch(plan: room, sessions: Array(fetched.prefix(limits.sessionsPerCommit)), position: position))
        }
    }

    /// Applies the chunk in one transaction.
    package func commit(_ output: BackupRestoreOutput, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        switch output {
        case .reclassify:
            let taken = try BackupReclassification.continueFollowUp(decryption: decryption, in: &txn)
            Log.backup.info("backup reclassification follow-up: \(taken, privacy: .public) events classified again")
            return .progressed(processed: taken)
        case .seed(let version):
            try RestoreProgressStore.seed(version, in: &txn)
            Log.backup.info("backup restore started for version \(version.rawValue, privacy: .public)")
            return .progressed(processed: 0)
        case .wrongVersion(let version):
            // The answer is about `version`: once another version is read, it says nothing about that one (the audit's C-8).
            guard try BackupStateStore.current(in: txn).known?.version == version else {
                return .discardedStale
            }
            try BackupStateStore.setTrust(.notApplicable, in: &txn)
            try reads.request(in: &txn)
            Log.backup.notice("backup restore of \(version.rawValue, privacy: .public) answered M_WRONG_ROOM_KEYS_VERSION; the version is read again")
            return .progressed(processed: 0)
        case .roomRefused(let plan):
            guard try isCurrent(plan, in: txn) else {
                return .discardedStale
            }
            try RestoreProgressStore.record(plan.room.room, version: plan.version, imported: 0, rejected: 0, state: .failed, in: &txn)
            try BackupReclassification.backupSettled(room: plan.room.room, decryption: decryption, in: &txn)
            return .progressed(processed: 0)
        case .room(let batch):
            guard try isCurrent(batch.plan, in: txn) else {
                held.discard(batch.plan.version, batch.plan.room.room)
                return .discardedStale
            }
            let interval = Signposts.begin(.backupChunk)
            defer { interval.end() }
            let counts = try BackupImport(decryption: decryption).apply(
                batch.sessions, room: batch.plan.room.room, version: batch.plan.version, generation: batch.plan.generation, in: &txn)
            try RestoreProgressStore.record(
                batch.plan.room.room, version: batch.plan.version, imported: counts.imported, rejected: counts.rejected,
                state: batch.position == .last ? .done : .pending, in: &txn)
            if case .last = batch.position {
                try BackupReclassification.backupSettled(room: batch.plan.room.room, decryption: decryption, in: &txn)
            }
            if let leaving = try RestoreProgressStore.counts(of: batch.plan.room.room, version: batch.plan.version, in: txn) {
                held.merging(batch.sessions, of: batch.plan.version, batch.plan.room.room, leaving: leaving)
            }
            Log.backup.info(
                "backup restore chunk: \(counts.imported, privacy: .public) imported, \(counts.skipped, privacy: .public) worse copies skipped, \(counts.rejected, privacy: .public) refused, \(counts.held, privacy: .public) held for their first message, \(counts.unattributable, privacy: .public) naming no signing key"
            )
            return .progressed(processed: batch.sessions.count)
        }
    }

    /// Drops the held copies of every room that is not pending for `version` on `snapshot`: done, failed, or of
    /// another version. Their last chunk committed, so nothing held for them is still needed.
    private func releaseSettledRooms(of version: BackupVersion, in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        var pending: Set<HeldRoomKey> = []
        for room in held.heldRooms() where room.version == version {
            if try RestoreProgressStore.state(of: room.room, version: version, in: snapshot) == .pending {
                pending.insert(room)
            }
        }
        held.retain(pending)
    }

    /// Whether the plan's version, generation and pending room are still current.
    private func isCurrent(_ plan: RestoreRoomPlan, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        let state = try BackupStateStore.current(in: txn)
        guard state.known?.version == plan.version, state.generation == plan.generation else {
            return false
        }
        return try RestoreProgressStore.state(of: plan.room.room, version: plan.version, in: txn) == .pending
    }

    /// `GET /room_keys/keys/{roomId}` and the decryption of every session, sorted by session ID.
    private func fetch(_ plan: RestoreRoomPlan) async throws(JobFailure) -> RoomFetch {
        guard let version = try? BackupVersionID(plan.version.rawValue) else {
            throw .classified(.localFault)
        }
        let sessions: [JSONKey: KeyBackupData]
        do {
            let received = try await sender.send(
                GetRoomKeysByRoomId(roomId: plan.room.roomId, version: version), scope: device.scope,
                options: SendOptions(priority: .maintenance, trace: TraceID.random()))
            sessions = received.value.sessions.entries
        } catch {
            switch error {
            case .rejected(.notFound, _): return .sessions([])
            case .rejected(.wrongRoomKeysVersion, _): return .wrongVersion
            case .rejected(.forbidden, _): return .refused
            case .rejected, .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired,
                .protocolViolation, .cancelled, .localFault:
                // Only `M_FORBIDDEN` is final for the room (the audit's C-7: before, any refusal marked the room's
                // restore failed for good); anything else fails the chunk, and the drain fetches the room again after
                // its growing pause.
                throw .classified(error.failureClass ?? .outcomeUnknown)
            }
        }
        return .sessions(await Self.decrypt(sessions, with: plan.key))
    }

    /// Decrypts every session of one room off the caller's executor.
    @concurrent private static func decrypt(_ sessions: [JSONKey: KeyBackupData], with key: BackupPrivateKey) async -> [RestoredSession] {
        sessions.sorted { $0.key.rawValue < $1.key.rawValue }.compactMap { entry in
            guard let session = try? FabricCore.MegolmSessionId(entry.key.rawValue) else {
                return nil
            }
            return RestoredSession(session: session, outcome: BackupSessionDecryption.decrypt(entry.value, filedAs: session, with: key), data: entry.value)
        }
    }
}

/// What one restore chunk does.
package enum BackupRestorePlan: Sendable {
    /// Classify again the next events of a room or session left with more than one call takes.
    case reclassify
    /// Create the pending rows for the restore against this version.
    case seed(BackupVersion)
    /// Restore one room.
    case room(RestoreRoomPlan)
}

/// One room to restore. Unloggable: it holds the backup key.
package struct RestoreRoomPlan: Sendable, CustomReflectable {
    /// The version.
    package let version: BackupVersion
    /// The generation it was read under.
    package let generation: BackupGeneration
    /// The room.
    package let room: PendingRestoreRoom
    /// The key that opens the version.
    package let key: BackupPrivateKey

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// What one restore chunk produced.
package enum BackupRestoreOutput: Sendable {
    /// Classify again the next events of a follow-up.
    case reclassify
    /// Seed the rows of this version.
    case seed(BackupVersion)
    /// Merge these sessions.
    case room(RestoreRoomBatch)
    /// The server refused the room's fetch for good.
    case roomRefused(RestoreRoomPlan)
    /// The server's current version is not this one.
    case wrongVersion(BackupVersion)
}

/// Decrypted sessions of one room for one transaction.
package struct RestoreRoomBatch: Sendable {
    /// The room's plan.
    package let plan: RestoreRoomPlan
    /// The sessions.
    package let sessions: [RestoredSession]
    /// Whether the room's sessions end with these.
    package let position: BatchPosition
}

/// One backed-up session after decryption.
package struct RestoredSession: Sendable {
    /// The session it is filed under.
    package let session: FabricCore.MegolmSessionId
    /// Its copy, or why it has none.
    package let outcome: BackupSessionOutcome
    /// The backup's copy as the server answered it, still encrypted to the backup key: held when the copy's owner cannot
    /// be named yet (`HeldBackupCopies`).
    package let data: KeyBackupData

    /// A restored session from its parts.
    package init(session: FabricCore.MegolmSessionId, outcome: BackupSessionOutcome, data: KeyBackupData) {
        self.session = session
        self.outcome = outcome
        self.data = data
    }
}

/// What fetching one room answered.
private enum RoomFetch {
    /// The room's decrypted sessions.
    case sessions([RestoredSession])
    /// The server refused for good (`M_FORBIDDEN`).
    case refused
    /// The version is no longer current.
    case wrongVersion
}

/// How much one transaction of a backup restore merges (EI 1.27, C72): the full restore's chunks and a history share's
/// restore merges (`ShareHistoryKind`) take the same count, so neither holds the writer longer than the other.
package struct BackupRestoreLimits: Sendable, Equatable {
    /// Copies merged per transaction.
    package let sessionsPerCommit: Int

    /// Production: 250 copies per transaction.
    package static let standard = BackupRestoreLimits(sessionsPerCommit: 250)

    /// Limits of `sessionsPerCommit`, raised to one when below, so every transaction makes progress.
    package init(sessionsPerCommit: Int) {
        self.sessionsPerCommit = max(sessionsPerCommit, 1)
    }
}
