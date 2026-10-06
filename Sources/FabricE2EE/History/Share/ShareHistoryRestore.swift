internal import FabricCore
internal import FabricJSON
internal import FabricStore
internal import os

/// The restore a history share runs for its room before building the bundle (EI 1.30 step 2): the room's
/// backed-up sessions, fetched by the share's `restore` step, are decrypted and merged like a restore chunk
/// (`BackupImport`), and the room is recorded as restored so neither the share nor the restore job fetches it
/// again for this version.
///
/// ```swift
/// try ShareHistoryRestore.apply(fetch, room: room, decryption: service, in: &txn)
/// ```
enum ShareHistoryRestore {
    /// Merges `fetch` when it belongs to the current version and a held key opens it; otherwise nothing.
    static func apply(_ fetch: RoomRestoreFetch, room: RoomId, decryption: DecryptionService, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let state = try BackupStateStore.current(in: txn)
        guard let version = state.known, fetch.version == version.version.rawValue, let key = try BackupKeys.openingKey(for: version, in: txn)
        else {
            Log.backup.notice("history share restore skipped: the fetched version is not the current one")
            return
        }
        let sessions = fetch.sessions.sorted { $0.key.rawValue < $1.key.rawValue }.compactMap { entry -> RestoredSession? in
            guard let session = try? MegolmSessionId(entry.key.rawValue) else {
                return nil
            }
            return RestoredSession(session: session, outcome: BackupSessionDecryption.decrypt(entry.value, filedAs: session, with: key))
        }
        let nid = try txn.intern(room)
        let counts = try BackupImport(decryption: decryption).apply(
            sessions, room: nid, version: version.version, generation: state.generation, in: &txn)
        try RestoreProgressStore.markRestored(nid, version: version.version, imported: counts.imported, rejected: counts.rejected, in: &txn)
        Log.backup.info("history share restored its room first: \(counts.imported, privacy: .public) imported")
    }
}
