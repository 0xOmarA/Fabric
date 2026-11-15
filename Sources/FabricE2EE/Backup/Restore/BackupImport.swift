internal import FabricCore
internal import FabricStore
internal import os

/// Merges decrypted backup sessions of one room in the caller's transaction (EI 1.21, 1.27), for the restore
/// job and the on-demand fetch alike.
///
/// Each session has its own outcome: a refused copy is counted and recorded on the events waiting for it
/// (`backupCopyUnusable`); a copy whose owner the store cannot name yet is held (`HeldBackupCopies`) until the first
/// message that asks for its session names its sender, and is never dropped for that reason; every other copy goes through the inbound merge with provenance `backup(version)`,
/// where it is stored, improves the held copy, or is skipped as a worse copy. A copy the merge stored or
/// improved is the backup's own copy and is marked as held by that version, so it is never uploaded back. The
/// waiting events of every merged session then decrypt within the transaction's 200-event budget.
///
/// ```swift
/// let counts = try BackupImport(decryption: service).apply(sessions, room: nid, version: v, generation: g, in: &txn)
/// ```
struct BackupImport {
    /// The inbound merge and late keys.
    let decryption: DecryptionService

    /// Applies `sessions` of `room` restored from `version` (current at `generation`).
    func apply(
        _ sessions: [RestoredSession], room: RoomNid, version: BackupVersion, generation: BackupGeneration, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> BackupImportCounts {
        var counts = BackupImportCounts()
        var waiting = WaitingSessions()
        var attribution = SessionAttribution()
        for restored in sessions {
            switch restored.outcome {
            case .failed(let failure):
                counts.rejected += 1
                try BackupReclassification.copyUnusable(restored.session, failure: failure, in: &txn)
                Log.backup.notice("a backed-up session is unusable (\(cases: failure))")
            case .copy(let decoded):
                guard let copy = try attribution.inboundCopy(decoded, room: room, provenance: .backup(version), in: txn) else {
                    if decoded.claimedEd25519 != nil {
                        try HeldBackupCopies.hold(restored.session, version: version, room: room, data: restored.data, in: &txn)
                        counts.held += 1
                    } else {
                        counts.unattributable += 1
                    }
                    continue
                }
                switch try decryption.merge(copy, waiting: &waiting, in: &txn) {
                case .stored, .improved:
                    counts.imported += 1
                    try BackupEligibility.markRestored(restored.session, generation: generation, in: &txn)
                case .authenticated:
                    counts.imported += 1
                case .unchanged:
                    counts.skipped += 1
                case .rejected:
                    counts.rejected += 1
                }
            }
        }
        _ = try decryption.decryptWaiting(waiting, in: &txn)
        return counts
    }
}

/// What applying one batch of backed-up sessions did.
struct BackupImportCounts: Sendable, Equatable {
    /// Copies stored or improving the held copy.
    var imported: Int64 = 0
    /// Copies no better than the held copy (`skippedWorseCopy`).
    var skipped: Int64 = 0
    /// Copies refused: unusable, or contradicting the held session.
    var rejected: Int64 = 0
    /// Copies whose owner the store cannot name yet, held for the first message that names it.
    var held: Int64 = 0
    /// Copies that name no signing key, so no message can bind them to a sender (the spec requires the key).
    var unattributable: Int64 = 0
}
