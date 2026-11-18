internal import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricStore
internal import os

/// Whether a composition applies `m.key_backup` to the backup state (EI 1.27; PN 1.3.7): a member owner does, so a
/// preference set on another device stops or resumes this device's uploads and asks for the version to be read; a guest
/// owner, which has no backup (EI 1.36), stores the document like any other and changes nothing.
package enum KeyBackupPreferenceIngest: Sendable {
    /// Each valid `m.key_backup` sets `backup_state.preference` through `BackupPreferences`, whose creator's registry
    /// holds `ReadBackupVersionKind`.
    case applied(BackupPreferences)
    /// The document is only stored.
    case ignored
}

/// Step 4 of a head segment for EI (DC 6.4; EI 1.27): the global account data the batch delivered, applied in the batch
/// transaction that stores it.
extension CryptoIngest {
    /// Applies the last `m.key_backup` of `events` (a later one in the same segment replaces an earlier one, as DC stores
    /// them). Content whose `enabled` is missing or not a boolean states no preference: the spec says clients MUST ignore
    /// such a value, so the stored preference becomes `unset` (what the configuration verdict reads from the same
    /// document) and no version read is asked for. A valid value that differs from the stored one is recorded and asks for
    /// the version to be read (`BackupPreferences`); the same value again changes nothing, so the echo of Fabric's own
    /// toggle, recorded when its patch was confirmed, writes nothing.
    package func applyAccountData(
        _ events: [Decoded<AccountDataEvent>], issuedAt: CommitSeq? = nil, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard case .applied(let preferences) = keyBackup else {
            return
        }
        var last: AccountDataEvent?
        for case .valid(let event, _) in events where event.type.rawValue == SecretStorageDocument.keyBackup.eventType {
            last = event
        }
        guard let event = last else {
            return
        }
        switch KeyBackupPreferenceReading(content: event.content) {
        case .stated(let content):
            try preferences.apply(content, issuedAt: issuedAt, in: &txn)
        case .ignored:
            guard try BackupStateStore.current(in: txn).preference != .unset else {
                return
            }
            try BackupStateStore.setPreference(.unset, in: &txn)
            Log.backup.notice("m.key_backup without a boolean enabled: the preference is ignored")
        }
    }
}

/// What one `m.key_backup` content states (spec "Server-side key backups", `m.key_backup`).
enum KeyBackupPreferenceReading: Sendable, Equatable {
    /// A boolean `enabled`.
    case stated(KeyBackupContent)
    /// `enabled` missing or not a boolean, or not an object: the value MUST be ignored.
    case ignored

    /// The reading of `content`.
    init(content: EventContentView) {
        guard let decoded = try? KeyBackupContent(json: content.view) else {
            self = .ignored
            return
        }
        self = .stated(decoded)
    }
}
