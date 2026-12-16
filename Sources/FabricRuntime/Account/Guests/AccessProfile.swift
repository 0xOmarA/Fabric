package import FabricCore
internal import FabricE2EE
internal import FabricNet
package import FabricNotify
internal import FabricSync
internal import FabricWork

/// Owner services use the same access profile as the sync and verification pipelines.
extension AccessProfile {
    /// Whether a verification request creates a direct chat (EI 1.36).
    var verificationChats: VerificationChats {
        switch self {
        case .member: .createdWhenNeeded
        case .guest: .neverCreated
        }
    }

    /// The decryption sources' backup status: a guest has no backup (EI 1.36).
    var backupStatus: any SessionBackupStatus {
        switch self {
        case .member: KeyBackupStatus()
        case .guest: NoKeyBackup()
        }
    }

    /// Whether `m.key_backup` from sync sets the backup preference (EI 1.27), with version reads created through
    /// `creator`: a member's does; a guest has no backup (EI 1.36), so the document is only stored.
    func keyBackupPreference(creator: IntentCreator, toggles: BackupToggleConfirmations) -> KeyBackupPreferenceIngest {
        switch self {
        case .member: .applied(BackupPreferences(creator: creator, toggles: toggles))
        case .guest: .ignored
        }
    }

    /// The evidence the identity gate is confirmed with (EI 1.7).
    var gateEvidence: GateEvidence {
        switch self {
        case .member: .serverMarker
        case .guest: .localEvidence
        }
    }

    /// Whether the owner sends key requests (EI 1.22).
    var keyRequests: KeyRequestPolicy {
        switch self {
        case .member: .ownDevices
        case .guest: .none
        }
    }

    /// Which server facts the owner refreshes (ES 1.2.5, DC 9.10).
    var factReads: ServerFactReads {
        switch self {
        case .member: .all
        case .guest: .versionsAndAuthMetadata
        }
    }

    /// Whether the ledger rings with Answer and Decline (ES 1.4.7's Calls row): always for a member, and for a guest only
    /// while the stored server facts advertise v1.2 (`GuestIncomingCalls`).
    package var incomingCalls: any IncomingCallOffer {
        switch self {
        case .member: AnswerableCalls()
        case .guest: GuestIncomingCalls()
        }
    }

    /// How a stream restart's device-list changes are learned (EI 1.14).
    var keyChanges: KeyChangeSource {
        switch self {
        case .member: .serverChanges
        case .guest: .markEveryListDirty
        }
    }
}
