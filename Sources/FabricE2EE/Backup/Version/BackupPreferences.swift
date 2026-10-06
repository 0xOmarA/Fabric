internal import FabricCore
package import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// Applies `m.key_backup` to the backup state (EI 1.27): DC's account-data step hands the event over in the
/// batch transaction that stores it.
///
/// `enabled: false` stops uploads until the user enables backup again; any change also asks for the current
/// version to be read, since another device that toggled backup may have created or replaced it.
///
/// ```swift
/// try BackupPreferences(creator: creator).apply(content, in: &txn)
/// ```
package struct BackupPreferences: Sendable {
    /// Requests the version read.
    private let reads: BackupVersionReads

    /// Preferences applied through `creator`, whose registry holds `ReadBackupVersionKind`.
    package init(creator: IntentCreator) {
        reads = BackupVersionReads(creator: creator)
    }

    /// Records the preference `content` states and requests a version read when it changed.
    package func apply(_ content: KeyBackupContent, in txn: inout WriteTransaction) throws(StoreFailure) {
        let preference: BackupPreference = content.enabled ? .enabled : .disabled
        guard try BackupStateStore.current(in: txn).preference != preference else {
            return
        }
        try BackupStateStore.setPreference(preference, in: &txn)
        try reads.request(in: &txn)
        Log.backup.info("m.key_backup applied: \(String(describing: preference), privacy: .public)")
    }
}
