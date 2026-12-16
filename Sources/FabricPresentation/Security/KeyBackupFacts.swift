package import FabricE2EE

/// The account's key backup as the Key backup row reads it: the stored `m.key_backup` choice with who turned it off,
/// and what Fabric's backup does now (DESIGN.md 3.14.12).
nonisolated package struct KeyBackupFacts: Sendable, Equatable {
    /// The stored choice.
    package let choice: KeyBackupChoice
    /// What the backup does.
    package let activity: KeyBackupActivity

    /// The facts from their parts.
    package init(choice: KeyBackupChoice, activity: KeyBackupActivity) {
        self.choice = choice
        self.activity = activity
    }
}

/// The user's stored `m.key_backup` choice as the Key backup row reads it (v1.19, EI 1.27).
nonisolated package enum KeyBackupChoice: Sendable, Equatable {
    /// No choice is stored: the row follows what Fabric does.
    case unset
    /// `enabled: true`.
    case enabled
    /// `enabled: false`, written from `writer`.
    case disabled(KeyBackupWriter)

    /// The choice of a stored preference, whose `disabled` was written by `writer`.
    package init(_ preference: BackupPreference, disabledBy writer: KeyBackupWriter) {
        switch preference {
        case .unset: self = .unset
        case .enabled: self = .enabled
        case .disabled: self = .disabled(writer)
        }
    }
}

/// Which device wrote `enabled: false`, as the synced `m.key_backup` tells (`KeyBackupWriterMark`): only a choice made
/// on another device gets its own help line.
nonisolated package enum KeyBackupWriter: Sendable, Equatable {
    /// This Mac: the synced copy carries this device's mark, or this Mac's own write has not come back yet.
    case thisMac
    /// Another of the account's devices: the synced copy reads `enabled: false` without this device's mark.
    case anotherDevice
}

/// What Fabric's key backup is doing now, which the help line reports whatever the stored choice says.
nonisolated package enum KeyBackupActivity: Sendable, Equatable {
    /// Backing up to a trusted current version with `remaining` keys still to upload.
    case backingUp(remaining: Int)
    /// Backing up to a trusted current version, nothing waiting.
    case upToDate
    /// No version, an untrusted one, or backup not running.
    case notBackingUp

    /// The activity of an account's backup state: running only to a known version this Mac trusts with the choice not
    /// `disabled`, without querying the pending count when uploads are off.
    package init<E: Error>(_ state: BackupState, pendingUploads: () throws(E) -> Int) throws(E) {
        guard state.known != nil, state.trust.allowsUpload, state.preference != .disabled else {
            self = .notBackingUp
            return
        }
        let count = try pendingUploads()
        self = count > 0 ? .backingUp(remaining: count) : .upToDate
    }
}
