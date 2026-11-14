internal import FabricAPI
internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricStore
internal import FabricWork
internal import os

/// The restore a history share runs for its room before building the bundle (EI 1.30 step 2), held to the same
/// rules as the full restore (EI 1.27, C72): nothing heavy on the writer.
///
/// The `restore` step reads the opening key on a reader snapshot, fetches the room with
/// `GET /room_keys/keys/{roomId}` and decrypts every session off the caller's executor; the decrypted sessions
/// are held in memory (`ShareRestoreFetches`) and the step's record only notes where they are. Each `merge` step
/// then merges the next 250 of them in its own transaction through `BackupImport`, so the writer never holds a
/// transaction longer than one restore chunk, whatever the room's size. The step that merges the last batch
/// records the room restored for the version, and classifies again its events still awaiting the backup, so
/// neither the share nor the restore job fetches it again.
///
/// A merge step whose held sessions are gone (a restart, another owner) fetches the room again and merges from
/// the start; already merged copies come back unchanged, so the counts the payload carries stay exact. A
/// version that changed, a key no longer held, or a room the restore job finished in the meantime ends the
/// restore and the share builds its bundle from what the store holds.
///
/// ```swift
/// let restore = ShareHistoryRestore(
///     limits: .standard, device: own, sender: coordinator, readers: readers, decryption: service, fetches: fetches)
/// let outcome = try await restore.fetch(room, options: options)     // runRemote(.restore)
/// return try restore.merge(progress, of: payload, in: &txn)          // runLocal(.merge)
/// ```
struct ShareHistoryRestore {
    /// How many copies one merge step merges in its transaction, the full restore's chunk (EI 1.27): held as the
    /// limits themselves so `ShareHistoryKind` reports the very value the merges use.
    let limits: BackupRestoreLimits

    /// This device.
    let device: OwnDevice
    /// The request coordinator.
    let sender: any RequestSender
    /// Reader snapshots, for the opening key outside any transaction.
    let readers: ReaderPool
    /// The inbound merge and late keys.
    let decryption: DecryptionService
    /// The decrypted sessions between the fetch and the merges.
    let fetches: ShareRestoreFetches

    /// Fetches and decrypts `room`'s backed-up sessions and holds them; `.skipped` when no held key opens the
    /// current version, or the server has no backup of that version or refuses.
    func fetch(_ room: RoomId, options: SendOptions) async throws(RemoteFailure) -> ShareRestoreFetch {
        let opening: OpeningKey?
        do {
            opening = try await readers.read { snapshot throws(StoreFailure) -> OpeningKey? in
                guard let version = try BackupStateStore.current(in: snapshot).known, let key = try BackupKeys.openingKey(for: version, in: snapshot)
                else {
                    return nil
                }
                return OpeningKey(version: version.version, key: key)
            }.value
        } catch {
            throw .classified(.storageTransient)
        }
        guard let opening, let version = try? BackupVersionID(opening.version.rawValue) else {
            return .skipped
        }
        let sessions: [JSONKey: KeyBackupData]
        do {
            sessions = try await sender.send(GetRoomKeysByRoomId(roomId: room, version: version), scope: device.scope, options: options).value.sessions.entries
        } catch {
            switch error {
            case .rejected(.notFound, _): sessions = [:]
            case .rejected: return .skipped
            case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .protocolViolation,
                .cancelled, .localFault:
                throw RemoteFailure(e2ee: error)
            }
        }
        let decrypted = await Self.decrypt(sessions, with: opening.key)
        return .fetched(ShareRestoreCursor(version: opening.version, fetch: fetches.store(decrypted), merged: 0))
    }

    /// Records the `restore` step's answer: the merges start, or the bundle is built from what the store holds.
    func fetched(_ outcome: ShareRestoreFetch, for payload: ShareHistoryPayload) -> StepResult<ShareHistoryStep, ShareHistoryPayload> {
        switch outcome {
        case .fetched(let cursor):
            let counts: RestoreRoomCounts =
                switch payload.stage {
                case .restoring(let restore): restore.counts
                case .planned, .built, .uploaded, .querying: RestoreRoomCounts(imported: 0, rejected: 0)
                }
            return .next(.merge, payload.at(.restoring(ShareRestore(counts: counts, position: .merging(cursor)))))
        case .skipped:
            Log.backup.notice("history share restore skipped: no held key opens the server's backup")
            return .next(.build, payload.at(.planned))
        }
    }

    /// Merges the next batch of the held fetch in this transaction, at most `limits.sessionsPerCommit` copies.
    func merge(_ restore: ShareRestore, of payload: ShareHistoryPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<ShareHistoryStep, ShareHistoryPayload>
    {
        guard case .merging(let cursor) = restore.position else {
            return .next(.restore, payload)
        }
        let state = try BackupStateStore.current(in: txn)
        guard let version = state.known, version.version == cursor.version, try BackupKeys.openingKey(for: version, in: txn) != nil else {
            fetches.release(cursor.fetch)
            Log.backup.notice("history share restore ended: the backup version changed")
            return .next(.build, payload.at(.planned))
        }
        let room = try txn.intern(payload.room)
        if try RestoreProgressStore.state(of: room, version: cursor.version, in: txn) == .done {
            fetches.release(cursor.fetch)
            return .next(.build, payload.at(.planned))
        }
        guard let sessions = fetches.sessions(cursor.fetch) else {
            Log.backup.info("history share restore fetches its room again: the held sessions are gone")
            return .next(.restore, payload.at(.restoring(ShareRestore(counts: restore.counts, position: .fetching))))
        }
        let start = min(cursor.merged, sessions.count)
        let end = start + min(limits.sessionsPerCommit, sessions.count - start)
        let counts = try BackupImport(decryption: decryption).apply(
            Array(sessions[start..<end]), room: room, version: cursor.version, generation: state.generation, in: &txn)
        let total = RestoreRoomCounts(imported: restore.counts.imported + counts.imported, rejected: restore.counts.rejected + counts.rejected)
        guard end == sessions.count else {
            return .next(.merge, payload.at(.restoring(ShareRestore(counts: total, position: .merging(cursor.advanced(to: end))))))
        }
        try RestoreProgressStore.markRestored(room, version: cursor.version, imported: total.imported, rejected: total.rejected, in: &txn)
        try BackupReclassification.backupSettled(room: room, decryption: decryption, in: &txn)
        fetches.release(cursor.fetch)
        Log.backup.info("history share restored its room first: \(total.imported, privacy: .public) imported")
        return .next(.build, payload.at(.planned))
    }

    /// Decrypts every session of one room off the caller's executor, sorted by session ID.
    @concurrent private static func decrypt(_ sessions: [JSONKey: KeyBackupData], with key: BackupPrivateKey) async -> [RestoredSession] {
        sessions.sorted { $0.key.rawValue < $1.key.rawValue }.compactMap { entry in
            guard let session = try? FabricCore.MegolmSessionId(entry.key.rawValue) else {
                return nil
            }
            return RestoredSession(session: session, outcome: BackupSessionDecryption.decrypt(entry.value, filedAs: session, with: key), data: entry.value)
        }
    }
}

/// What a history share's `restore` step answered.
package enum ShareRestoreFetch: Sendable {
    /// The room's sessions are decrypted and held; the merges start at this cursor.
    case fetched(ShareRestoreCursor)
    /// Nothing to restore: no held key opens the current version, or the server refused the fetch.
    case skipped
}

/// The current version with the key that opens it. Unloggable: it holds the backup key.
private struct OpeningKey: Sendable, CustomReflectable {
    /// The version.
    let version: BackupVersion
    /// Its key.
    let key: BackupPrivateKey

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    var customMirror: Mirror { Mirror(self, children: []) }
}
