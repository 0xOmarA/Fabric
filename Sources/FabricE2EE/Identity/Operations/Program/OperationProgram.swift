internal import FabricProtocol

/// The journal of each identity operation as data (EI 1.28, C67: "the order here is data, not code paths"):
/// an ordered list of phases, each with its journal step number, which `e2ee.identityOperation` walks one
/// request at a time.
///
/// A phase is one of a few shapes the kind knows how to run: a check (one or more reads, then a decision), a
/// group of secret-storage patches (each through DC's fetch, merge, put, verify), an identity upload, a device
/// signature, a backup version read, create, sign or delete, a wait for the backup jobs, or the end. A patch
/// group says where its writes resume after a failure, a restart or a handover: from the check before it
/// (`resetIdentity` steps 6, 7 and 9, `resetBackup`'s key write) or by fetching the document again (every
/// patch whose precondition lives in the patch itself).
///
/// ```swift
/// let steps = OperationProgram.steps(for: .resetIdentity)
/// steps[6]   // ProgramStep(number: 6, phase: .patches(.describeNewKey, resume: .check(at: 5), onPrecondition: .fault))
/// ```
enum OperationProgram {
    /// The main sequence of `kind`.
    static func steps(for kind: IdentityOperationKind) -> [ProgramStep] {
        switch kind {
        case .bootstrapCrossSigning: bootstrap
        case .setupRecovery: setupRecovery
        case .changeRecoveryKey(.newKey): changeToNewKey
        case .changeRecoveryKey(.currentDefault): changeToCurrentDefault
        case .adoptIdentity: adoptIdentity
        case .adoptBackupKey: adoptBackupKey
        case .enableBackup: enableBackup
        case .disableBackup: disableBackup
        case .resetBackup: resetBackup
        case .resetIdentity: resetIdentity
        case .removeOtherCopies: removeOtherCopies
        }
    }

    /// EI 1.28 `bootstrapCrossSigning`: generate (sealed at start), publish, confirm, sign this device.
    private static let bootstrap: [ProgramStep] = [
        ProgramStep(1, .prepareIdentity),
        ProgramStep(2, .publishIdentity),
        ProgramStep(3, .check(.publication)),
        ProgramStep(4, .signDevice),
        ProgramStep(5, .finish),
    ]

    /// EI 1.28's thirteen `resetIdentity` steps.
    private static let resetIdentity: [ProgramStep] = [
        ProgramStep(1, .prepareIdentity),
        ProgramStep(1, .check(.seenDefault)),
        ProgramStep(2, .publishIdentity),
        ProgramStep(3, .check(.publication)),
        ProgramStep(4, .signDevice),
        ProgramStep(5, .check(.masterStillOurs)),
        ProgramStep(6, .patches(.describeNewKey, resume: .check(at: 5), onPrecondition: .fault)),
        ProgramStep(7, .patches(.addCrossSigning, resume: .check(at: 5), onPrecondition: .fault)),
        ProgramStep(8, .check(.masterStillOurs)),
        ProgramStep(9, .patches(.switchDefault, resume: .check(at: 8), onPrecondition: .fault)),
        ProgramStep(10, .check(.switchConfirmed(retryFrom: 8))),
        ProgramStep(11, .patches(.removeStaleCrossSigning, resume: .refetch, onPrecondition: .fault)),
        ProgramStep(12, .check(.carryDecision)),
        ProgramStep(12, .patches(.carryBackupKey, resume: .refetch, onPrecondition: .recheck(at: 12))),
        ProgramStep(12, .signBackup),
        ProgramStep(13, .finish),
    ]

    /// EI 1.28 `setupRecovery`: describe N, store the held secrets under N, then the compare-and-set switch
    /// from no default, which detects a recovery set up concurrently elsewhere. The backup key is among the held
    /// secrets only when it opens the version read just before; when that read found no version, the same patches
    /// remove every copy in `m.megolm_backup.v1` read with it, such as one under a key that is no longer the default
    /// (EI 1.26: the key in `m.megolm_backup.v1` always opens a version that holds every key).
    private static let setupRecovery: [ProgramStep] = [
        ProgramStep(1, .prepareSecretStorage),
        ProgramStep(1, .check(.seenDefault)),
        ProgramStep(2, .patches(.describeNewKey, resume: .refetch, onPrecondition: .fault)),
        ProgramStep(3, .check(.carryDecision)),
        ProgramStep(3, .patches(.addHeldSecrets, resume: .refetch, onPrecondition: .recheck(at: 3))),
        ProgramStep(4, .patches(.switchDefault, resume: .refetch, onPrecondition: .compensate(.recoveryCreatedElsewhere))),
        ProgramStep(5, .finish),
    ]

    /// EI 1.28 `changeRecoveryKey` to a new key: add every held secret under N, switch from O to N by
    /// compare-and-set, then remove the O entries it re-encrypted. A held backup key that does not open the version read
    /// before the adds is not one of them, so `m.megolm_backup.v1` keeps its copy under O, which may be the only copy of
    /// the current version's key (another device reset the backup); the verdict then asks for that older key. When that
    /// read found no version, the adds remove every copy in `m.megolm_backup.v1` read with it, O's included: none opens a
    /// version, and one left under O would be a backup key that opens nothing, whose repair needs a version.
    private static let changeToNewKey: [ProgramStep] = [
        ProgramStep(1, .prepareSecretStorage),
        ProgramStep(1, .check(.seenDefault)),
        ProgramStep(2, .patches(.describeNewKey, resume: .refetch, onPrecondition: .fault)),
        ProgramStep(3, .check(.carryDecision)),
        ProgramStep(3, .patches(.addHeldSecrets, resume: .refetch, onPrecondition: .recheck(at: 3))),
        ProgramStep(4, .patches(.switchDefault, resume: .refetch, onPrecondition: .compensate(.concurrentRecoveryKeyChange))),
        ProgramStep(5, .patches(.removeOldCopies, resume: .refetch, onPrecondition: .recheck(at: 3))),
        ProgramStep(6, .finish),
    ]

    /// `changeRecoveryKey` to the current default: every held secret written under the default the user
    /// entered (EI 1.26 repairs); the pointer stays. The backup key is written only when it opens the version read just
    /// before, so a stale held key never overwrites the default key's copy of the current version's key. When that read
    /// found no version, every copy in `m.megolm_backup.v1` read with it is removed, so this repair also clears a copy
    /// left under an older key, which opens nothing (`secretEncryptedWithNonDefaultKey(m.megolm_backup.v1, _)` with no
    /// version, whose adoption by the older key cannot succeed).
    private static let changeToCurrentDefault: [ProgramStep] = [
        ProgramStep(1, .prepareSecretStorage),
        ProgramStep(1, .check(.seenDefault)),
        ProgramStep(2, .check(.carryDecision)),
        ProgramStep(2, .patches(.addHeldSecrets, resume: .refetch, onPrecondition: .recheck(at: 2))),
        ProgramStep(3, .finish),
    ]

    /// `adoptIdentity`: open the secrets with the entered key and read the backup version with them, keep the secrets
    /// that derive the published keys and the backup key that opens the version read, sign this device, and sign the
    /// backup version when its key matched (EI 1.24, 1.27 trust by key match).
    private static let adoptIdentity: [ProgramStep] = [
        ProgramStep(1, .check(.unlockSecrets)),
        ProgramStep(2, .signDevice),
        ProgramStep(3, .signBackup),
        ProgramStep(4, .finish),
    ]

    /// `adoptBackupKey`: open only `m.megolm_backup.v1` with the entered key and read the backup version with it; keep the
    /// key when it derives the version's public key (adopting the version and restoring it), and sign the version with
    /// the master key when this device holds the published identity (EI 1.27 trust by key match, 1.28 step 12 c).
    private static let adoptBackupKey: [ProgramStep] = [
        ProgramStep(1, .check(.unlockBackupKey)),
        ProgramStep(2, .signBackup),
        ProgramStep(3, .finish),
    ]

    /// `enableBackup` (EI 1.27 "Creating a version"): read, create, read again, yield to a concurrent winner,
    /// read again before adopting our own version and once more after storing its key (a device that read no
    /// version before ours existed may create a later one that wins; ours then yields from step 7 or 9 back to
    /// step 5), store the key until the read-back after it shows it, enable the preference. Started without the
    /// default key, the operation stores no key: it removes every copy `m.megolm_backup.v1` holds instead (each is
    /// of a key that opens no version) until the read-back finds none.
    private static let enableBackup: [ProgramStep] = [
        ProgramStep(1, .prepareBackup),
        ProgramStep(1, .check(.seenDefault)),
        ProgramStep(2, .check(.backupBefore)),
        ProgramStep(3, .createBackup),
        ProgramStep(4, .check(.backupAfterCreate)),
        ProgramStep(5, .deleteBackup(.ourLosingVersion)),
        ProgramStep(6, .check(.winnerKey)),
        ProgramStep(7, .check(.stillWinning)),
        ProgramStep(7, .adoptBackup),
        ProgramStep(8, .check(.backupCopiesWithoutKey)),
        ProgramStep(8, .patches(.storeBackupKey, resume: .refetch, onPrecondition: .fault)),
        ProgramStep(9, .check(.backupKeyStored)),
        ProgramStep(10, .patches(.enableBackupPreference, resume: .refetch, onPrecondition: .fault)),
        ProgramStep(11, .finish),
    ]

    /// `disableBackup` (EI 1.27, 1.28): `m.key_backup` set to `{enabled: false}`, nothing else. The patch carries its own
    /// precondition (none can fail: the flag is set whatever it was), so a resume fetches the document again.
    private static let disableBackup: [ProgramStep] = [
        ProgramStep(1, .patches(.disableBackupPreference, resume: .refetch, onPrecondition: .fault)),
        ProgramStep(2, .finish),
    ]

    /// `resetBackup` (EI 1.27): restore V afresh (or take the consent), check that this device now holds every key V
    /// holds (or no more than the consent named), create V' and adopt it, wait until every key is in V', then
    /// replace the key in secret storage from its check step, then delete V. Started without the default key (the
    /// user went on without the recovery key), the key step stores nothing and removes every copy instead, so the
    /// configuration verdict reads `backupKeyMissingFromSecretStorage` and asks for the recovery key until it is entered.
    /// With backup turned off it ends before restoring or creating anything; when the upload wait ends with V' still the
    /// current version and nothing uploading to it (backup turned off elsewhere, or V' not trusted), it deletes V' instead
    /// of V, so V is the current version again, and ends.
    private static let resetBackup: [ProgramStep] = [
        ProgramStep(1, .prepareBackup),
        ProgramStep(1, .check(.seenDefault)),
        ProgramStep(2, .check(.backupBefore)),
        ProgramStep(3, .awaitRestore),
        ProgramStep(3, .check(.replacedKeysHeld)),
        ProgramStep(4, .createBackup),
        ProgramStep(5, .check(.backupAfterCreate)),
        ProgramStep(6, .deleteBackup(.ourLosingVersion)),
        ProgramStep(7, .adoptBackup),
        ProgramStep(8, .awaitUploads),
        ProgramStep(9, .check(.backupKeyStaleSet)),
        ProgramStep(10, .patches(.storeBackupKey, resume: .check(at: 9), onPrecondition: .fault)),
        ProgramStep(11, .deleteBackup(.previousVersion)),
        ProgramStep(11, .deleteBackup(.abandonedVersion)),
        ProgramStep(12, .finish),
    ]

    /// `removeOtherCopies`: one patch, no key.
    private static let removeOtherCopies: [ProgramStep] = [
        ProgramStep(1, .patches(.removeOtherCopies, resume: .refetch, onPrecondition: .fault)),
        ProgramStep(2, .finish),
    ]
}

/// One phase of a journal with its step number.
struct ProgramStep: Sendable, Equatable {
    /// The journal step number (several phases may share one: EI 1.28 step 12 is a decision, a patch and a
    /// signature).
    let number: Int64
    /// What the phase does.
    let phase: Phase

    /// A step from its parts.
    init(_ number: Int64, _ phase: Phase) {
        self.number = number
        self.phase = phase
    }
}

/// What one phase of a journal does.
enum Phase: Sendable, Equatable {
    /// Local: build the signed cross-signing upload from the sealed seeds, and the new key's description.
    case prepareIdentity
    /// Local: the new secret-storage key's ID and description, and the held-key precondition.
    case prepareSecretStorage
    /// Local: the backup key's public half and the signed auth data.
    case prepareBackup
    /// `POST /keys/device_signing/upload` with the frozen body (UIA parks here).
    case publishIdentity
    /// Reads, then a decision.
    case check(CheckKind)
    /// A group of secret-storage patches.
    case patches(PatchGroup, resume: PatchResume, onPrecondition: PreconditionPolicy)
    /// Sign this device with the self-signing key once its keys are published (EI 1.12), then read it back.
    case signDevice
    /// Add this account's master signature to the backup version's `auth_data` (re-read, add, read back).
    case signBackup
    /// `POST /room_keys/version` with the frozen auth data.
    case createBackup
    /// `DELETE /room_keys/version/{v}`.
    case deleteBackup(BackupDeletion)
    /// Local: hold the new backup key and record the version uploads go to (W8.3's `backup_state`).
    case adoptBackup
    /// Restore the old version afresh and wait until that restore finished (nothing when the user consented to the
    /// loss, or when no held key opens the old version).
    case awaitRestore
    /// Wait until no stored session is waiting for upload to the new version.
    case awaitUploads
    /// Local: drop the material and end.
    case finish
}

/// The reads and decision of a check phase.
enum CheckKind: Sendable, Equatable {
    /// Record the default key the server names now (EI 1.28 step 1's O).
    case seenDefault
    /// The published master equals the generated one (EI 1.28 step 3); also stores the new keys locally.
    case publication
    /// The published master still equals the generated one (EI 1.28 steps 5 and 8); otherwise compensation, then
    /// `concurrentReset`. Step 5 compensates too: steps 6 and 7 resume from it, so a write of theirs whose
    /// response was lost may have landed before another identity was published; with nothing planned yet the
    /// compensation ends at once.
    case masterStillOurs
    /// Master still ours and the default is N; freeze the stale sets (EI 1.28 step 10).
    case switchConfirmed(retryFrom: Int64)
    /// `m.megolm_backup.v1`, then the version: whether the held backup key opens the current version, so the backup is
    /// carried forward (EI 1.28 step 12 a, b, c) and `addHeldSecrets` stores the key only then; with no version, the key
    /// IDs read are frozen as the stale set that `addHeldSecrets` and step 12 (b) remove.
    case carryDecision
    /// Open the secrets with the entered key and keep the valid ones (adoption).
    case unlockSecrets
    /// Open `m.megolm_backup.v1` with the entered key and keep the backup key when it opens the version read with it
    /// (`adoptBackupKey`).
    case unlockBackupKey
    /// The backup version before creating one.
    case backupBefore
    /// The backup version after creating one: ours, or a concurrent winner.
    case backupAfterCreate
    /// A winner's key from secret storage.
    case winnerKey
    /// `enableBackup` whose version won its read-back: before adopting it, the version is read again; a later
    /// version another device created meanwhile wins instead, and the operation yields to it from step 5.
    case stillWinning
    /// `enableBackup` whose version won: after its key write, the version and `m.megolm_backup.v1` are read again.
    /// Still current and the key under the default opens it: on. Still current but the key was overwritten (a
    /// device that lost late wrote its own): the key is stored again, at most five rounds. Another version current:
    /// ours lost late and yields from step 5. Without the default key the write was a removal: still current and no
    /// copy left: on; a copy written since is removed again, in the same rounds. The default key is read too: another
    /// than the one the key went under ends the operation `concurrentRecoveryKeyChange` (the audit's S-4).
    case backupKeyStored
    /// `enableBackup` whose version won and which the user started without the default key: no version existed
    /// before ours and our key is stored nowhere, so every copy in `m.megolm_backup.v1` is of a key that opens no
    /// version. Their key IDs are frozen as the stale set step 8 removes, so the configuration verdict reports
    /// `backupKeyMissingFromSecretStorage` (whose repair stores the key once the user enters it) and not a copy that
    /// looks like ours (EI 1.26).
    case backupCopiesWithoutKey
    /// The key IDs other than the default in `m.megolm_backup.v1`, frozen as the stale set (EI 1.27 step 4). A
    /// `resetBackup` the user went on with without the recovery key freezes every key ID instead: the new version's key
    /// is held only on this device, so no copy there opens it, and one left in place would make the configuration verdict
    /// read `consistent` while a new device that enters the recovery key gets a key that opens no current version.
    case backupKeyStaleSet
    /// The version to replace is still current and this device holds every key it holds, or the server holds no
    /// more keys than the user consented to lose; otherwise `consentRequired` naming the server's count (EI 1.27
    /// step 1, C73). The count of held sessions known to be in that version is frozen when the check is entered,
    /// before the read, so an upload that lands between them can only add to the keys at risk, never hide one.
    case replacedKeysHeld
}

/// The patches of one patch phase, planned when the phase is entered.
enum PatchGroup: Sendable, Equatable {
    /// `describeKey(N)`.
    case describeNewKey
    /// `addEncryption(N)` of each new cross-signing private key (reset).
    case addCrossSigning
    /// `addEncryption(target)` of each held private key (setup, change), and with no backup version
    /// `removeEncryption(stale set)` on `m.megolm_backup.v1`.
    case addHeldSecrets
    /// The default switch to N: unconditional for a reset, compare-and-set otherwise.
    case switchDefault
    /// `removeEncryption(stale set)` on each cross-signing secret (EI 1.28 step 11).
    case removeStaleCrossSigning
    /// `m.megolm_backup.v1`: `addEncryption(N)` and `removeEncryption(stale set)` (EI 1.28 step 12a).
    case carryBackupKey
    /// `removeEncryption(O)` on each secret re-encrypted under N (`changeRecoveryKey`).
    case removeOldCopies
    /// `removeEncryption(keyIds)` on one secret (the repair).
    case removeOtherCopies
    /// `m.megolm_backup.v1`: the backup key under the default, minus the frozen stale set (`enableBackup`,
    /// `resetBackup` step 4).
    case storeBackupKey
    /// `m.key_backup` `enabled: true`.
    case enableBackupPreference
    /// `m.key_backup` `enabled: false` (`disableBackup`).
    case disableBackupPreference
}

/// Where a patch phase's writes resume after a failure, a restart or a handover.
enum PatchResume: Sendable, Equatable {
    /// Back to the check at this step number, never resending without it (attack R2-INTEGRITY-10).
    case check(at: Int64)
    /// Fetch the document again and merge (the precondition lives in the patch).
    case refetch
}

/// What a patch whose precondition fails means in its phase.
enum PreconditionPolicy: Sendable, Equatable {
    /// Undo the operation's entries, then end this way.
    case compensate(IdentityOperationEnd)
    /// Back to the check at this step number, which reads again and decides again (the backup-key patches, whose
    /// expected entries another device changed since the check read them: the audit's S-3); at most five rounds, as for
    /// an overwritten write (`overwriteRounds`), then `concurrentEditing`.
    case recheck(at: Int64)
    /// A Fabric bug: the phase's patches have no precondition that can fail.
    case fault
}

/// Which backup version a delete removes.
enum BackupDeletion: Sendable, Equatable {
    /// The still-empty version this operation created when a concurrent one won.
    case ourLosingVersion
    /// The replaced version V, once V' holds every key (`resetBackup` step 5).
    case previousVersion
    /// The version V' `resetBackup` created and adopted, when its upload wait ended with nothing uploading to it while it
    /// is still current (`resetBackup` step 8): V' holds only part of the keys and its key is only on this Mac, so it
    /// goes and V, whose key secret storage still holds, is the current version again.
    case abandonedVersion
}
