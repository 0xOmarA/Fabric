package import FabricAccount
internal import FabricE2EE
internal import FabricNet
package import FabricNotify
internal import FabricSync
internal import FabricWork

/// Which work an owner composes (PN 1.3.7), chosen from the account's access when the owner is built: the row is re-read
/// under the lock (`AccountContext.access`), so a guest owner never contains work that would send an operation outside
/// `guest_access.md`'s list. FabricNet refuses such an operation for a guest token anyway (ES 1.3.7); in a guest owner
/// that refusal is a defect, logged at `fault`.
///
/// Every kind and command handler stays registered in both profiles, so a creator never meets an unregistered kind and
/// no command row holds a lane (backbone 4.2); the profile picks variants at construction (EI 1.36, DC 9.10), never by a
/// check inside a running step.
///
/// ```swift
/// switch context.access {
/// case .member: drivers.append(CrossSigningDriver(...))
/// case .guest: break
/// }
/// ```
package enum AccessProfile: Sendable, Equatable {
    /// Everything backbone 10.3 registers.
    case member
    /// Only work whose every request is on `guest_access.md`'s list (EI 1.36, DC 9.10).
    case guest

    /// The profile of a row of `access`: an access this build does not know never reaches an owner (it is not loadable),
    /// and would get the smaller profile if it did.
    package init(_ access: AccountAccess) {
        switch access {
        case .member: self = .member
        case .guest, .unknown: self = .guest
        }
    }

    /// DC's variant of the profile (DC 9.10).
    var dataCore: DataCoreProfile {
        switch self {
        case .member: .member
        case .guest: .guest
        }
    }

    /// Which verification flows the account runs (EI 1.24, 1.36).
    var verification: VerificationPolicy {
        switch self {
        case .member: .member
        case .guest: .guest
        }
    }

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
