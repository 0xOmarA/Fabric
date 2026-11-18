internal import FabricCore
package import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// Applies `m.key_backup` to the backup state (EI 1.27): DC's account-data step hands the event over in the
/// batch transaction that stores it.
///
/// `enabled: false` stops uploads until the user enables backup again; any change also asks for the current
/// version to be read, since another device that toggled backup may have created or replaced it. A value from a sync
/// request issued before this process confirmed the user's own toggle is not applied when it differs: it may be the
/// document as it was before that write (`BackupToggleConfirmations`, the audit's S-6).
///
/// ```swift
/// try BackupPreferences(creator: creator).apply(content, in: &txn)
/// ```
package struct BackupPreferences: Sendable {
    /// Requests the version read.
    private let reads: BackupVersionReads
    /// The commit at which this process last confirmed the user's own toggle.
    private let toggles: BackupToggleConfirmations

    /// Preferences applied through `creator`, whose registry holds `ReadBackupVersionKind`, held back by `toggles` (shared
    /// with the identity operations that confirm the user's toggles).
    package init(creator: IntentCreator, toggles: BackupToggleConfirmations = BackupToggleConfirmations()) {
        reads = BackupVersionReads(creator: creator)
        self.toggles = toggles
    }

    /// Records the preference `content` states and requests a version read when it changed, unless the sync request it
    /// came with was issued (`issuedAt`) before this process confirmed the user's own toggle.
    package func apply(_ content: KeyBackupContent, issuedAt: CommitSeq? = nil, in txn: inout WriteTransaction) throws(StoreFailure) {
        let preference: BackupPreference = content.enabled ? .enabled : .disabled
        guard try BackupStateStore.current(in: txn).preference != preference else {
            return
        }
        if let issuedAt, toggles.predatesConfirmation(issuedAt: issuedAt) {
            Log.backup.notice("m.key_backup from a sync issued before the user's own toggle was confirmed; not applied")
            return
        }
        try BackupStateStore.setPreference(preference, in: &txn)
        try reads.request(in: &txn)
        Log.backup.info("m.key_backup applied: \(cases: preference)")
    }
}
