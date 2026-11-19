package import FabricStore

// Persisted codes of `backup_state` and `restore_progress` (EI 1.5, 1.27), declared by the package whose
// repositories write them, with the values the DDL comments list. Codes are append-only: a later build adds
// codes and never renumbers, and a reader that meets a code it does not know reports `corruptRow`.

/// `backup_state.read_state`: what Fabric knows about the server's current backup version (EI 1.27).
package enum BackupReadState: Int64, PersistedCode, CaseIterable, Sendable {
    /// `GET /room_keys/version` has not answered yet since the store was created.
    case neverRead = 1
    /// The server named a version; `version` and `auth_data` hold it.
    case known = 2
    /// The server answered that no backup version exists.
    case confirmedAbsent = 3
    /// The server named a version whose `auth_data` Fabric cannot read (no `public_key`, or not a valid object); `version`
    /// holds it and `auth_data` is NULL. Nothing uploads to it and nothing restores from it, but the server has a backup:
    /// it is never read as "no backup", so no held copy is dropped for it (store version 15, the audit's Y-1).
    case unusable = 4
}

/// `backup_state.trust`: the case of `BackupTrust` evaluated for the version last read (EI 1.27).
///
/// The payloads of the trust cases are not stored: they are re-derived from the private keys and devices held
/// whenever the trust is evaluated again, so a stored code never outlives the inputs it came from.
package enum BackupTrustCode: Int64, PersistedCode, CaseIterable, Sendable {
    /// `BackupTrust.signedByMaster`.
    case signedByMaster = 1
    /// `BackupTrust.signedByVerifiedOwnDevice`.
    case signedByVerifiedOwnDevice = 2
    /// `BackupTrust.keyMatchesTrustedKey`.
    case keyMatchesTrustedKey = 3
    /// `BackupTrust.untrusted`.
    case untrusted = 4
    /// `BackupTrust.notApplicable`: no version, or the version must be read again before anything uploads
    /// (after an upload answered `M_WRONG_ROOM_KEYS_VERSION` or `M_NOT_FOUND`, EI 1.27).
    case notApplicable = 5

    /// Whether uploads may go to a version of this trust.
    package var allowsUpload: Bool {
        switch self {
        case .signedByMaster, .signedByVerifiedOwnDevice, .keyMatchesTrustedKey: true
        case .untrusted, .notApplicable: false
        }
    }
}

/// `backup_state.preference`: what `m.key_backup` says about the user's choice (EI 1.27).
package enum BackupPreference: Int64, PersistedCode, CaseIterable, Sendable {
    /// No `m.key_backup` event has been seen.
    case unset = 1
    /// `m.key_backup.enabled` is true.
    case enabled = 2
    /// `m.key_backup.enabled` is false: nothing uploads until the user enables backup.
    case disabled = 3
}

/// `restore_progress.state`: how far the full restore of one room got (EI 1.27).
package enum RestoreRoomState: Int64, PersistedCode, CaseIterable, Sendable {
    /// Not fetched yet, or fetched by a process that did not finish it.
    case pending = 1
    /// Every session the backup held for the room was imported or refused.
    case done = 2
    /// The server refused the room's fetch for good.
    case failed = 3
}
