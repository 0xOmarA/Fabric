package import FabricCore
internal import FabricCrypto
package import FabricStore
internal import os

/// A backup decryption key the user typed where the recovery key goes (EI 1.26 `backupUntrusted`, 1.27; spec
/// "Server-side key backups": the user entering the key is a trusted source of it). An older client may have made a
/// backup without secret storage, so its key is all the user has.
///
/// The key is adopted only when it derives the current version's `public_key` (`BackupKeys.adopt`, source `userEntry`):
/// it is held, the version's trust is evaluated again, which makes it `keyMatchesTrustedKey`, and the version's restore
/// starts afresh in the same transaction. It is never written to secret storage; that happens only if the user later
/// sets up recovery, whose `addHeldSecrets` stores every held key.
///
/// ```swift
/// switch try EnteredBackupKey.adopt(typed, own: own, in: &txn) {
/// case .adopted: ...                       // restoring
/// case .notABackupKey, .noKnownVersion, .doesNotOpenVersion: ...   // the input is wrong
/// }
/// ```
package enum EnteredBackupKey {
    /// Adopts `text` as the backup key of `own`'s account when it opens the current version.
    package static func adopt(_ text: RecoveryKeyText, own: OwnDevice, in txn: inout WriteTransaction) throws(StoreFailure)
        -> EnteredBackupKeyOutcome
    {
        guard let key = try? BackupPrivateKey(representation: text) else {
            return .notABackupKey
        }
        switch try BackupKeys.adopt(key, source: .userEntry, own: own, in: &txn) {
        case .noKnownVersion:
            return .noKnownVersion
        case .doesNotOpenVersion:
            return .doesNotOpenVersion
        case .adopted:
            guard let version = try BackupStateStore.current(in: txn).known?.version else {
                return .noKnownVersion
            }
            try RestoreProgressStore.restart(version, in: &txn)
            Log.backup.info("an entered backup key opens the current version; restoring it")
            return .adopted
        }
    }
}

/// What entering a backup key did.
package enum EnteredBackupKeyOutcome: Sendable, Equatable {
    /// Held; the version is trusted and its restore started.
    case adopted
    /// The text is not a key in the spec's key representation.
    case notABackupKey
    /// No backup version is known (never read, or the server has none): nothing stored.
    case noKnownVersion
    /// The key derives another public key than the current version's: nothing stored.
    case doesNotOpenVersion
}
