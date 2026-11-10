package import FabricE2EE
package import FabricProtocol

/// The security action that performs the key-storage verdict's one repair (EI 1.26: every repair comes from the verdict,
/// and after it the same verdict is read again), as the pane offers it. The mapping is one exhaustive switch over
/// `ConfigurationRepair`, so a new repair cannot exist without an offer, and every offer names the `SecurityAction` cases
/// `SecurityGateway` runs for it. The pane draws the offer in wave 14 (W14.11); the user's input (a recovery entry, a
/// recovery choice, a confirmation) completes the action.
///
/// ```swift
/// let offer = SecurityRepairOffer(overview.keyStorage.repair)
/// if case .storeHeldSecrets = offer { actions.begin(offer.storeHeldSecrets(with: entry)) }
/// ```
nonisolated package enum SecurityRepairOffer: Sendable, Equatable {
    /// Nothing to repair.
    case nothing
    /// The configuration is still loading.
    case waitForData
    /// `setUpRecovery` (`SecurityAction.setUpRecovery` with the user's choice).
    case setUpRecovery
    /// Write the held keys under the default key (`SecurityAction.storeHeldSecrets` with the recovery entry).
    case storeHeldSecrets
    /// Re-encrypt under the default key; `secret` is under `key`, whose entry obtains it when this device does not hold it
    /// (`SecurityAction.reencryptUnderDefault`). For `m.megolm_backup.v1` the Key backup row also offers Reset Key Backup…
    /// for a user who no longer has that key (EI 1.28 step 12 c).
    case reencryptUnderDefault(secret: SecretName, key: SecretStorageKeyId)
    /// Enter the recovery key or the backup key (`SecurityAction.enterRecovery`), or reset the backup with consent
    /// (`SecurityAction.resetBackup`, the new backup key stored under the default key the entry unlocks): the repair of
    /// `backupUntrusted` and `backupKeyMismatchesBackupVersion`.
    case enterRecoveryOrResetBackup
    /// Remove the other copies after the user confirms (`SecurityAction.removeOtherCopies`).
    case removeOtherCopies(SecretName, [SecretStorageKeyId])
    /// Verify this device again (`SecurityAction.startVerification(.ownDevices)`): the repair of
    /// `privateKeysMismatchPublished`, whose stale keys are useless once another device reset the identity; the
    /// verification's secret sharing replaces them (EI 1.24 step 2). No action drops them on its own.
    case verifyThisDevice
    /// A repair no security action performs yet: resuming an identity operation's publication (`resumeOperation`; its
    /// journal resumes by itself at the next acquisition, and a parked one waits for the answer its own prompt asks for).
    case notYetAvailable(ConfigurationRepair)

    /// The offer of `repair`.
    package init(_ repair: ConfigurationRepair) {
        switch repair {
        case .none: self = .nothing
        case .wait: self = .waitForData
        case .setupRecovery: self = .setUpRecovery
        case .storeHeldSecrets: self = .storeHeldSecrets
        case .reencryptUnderDefault(let secret, let key): self = .reencryptUnderDefault(secret: secret, key: key)
        case .adoptBackupKeyOrResetBackup, .enterRecoveryKeyOrResetBackup: self = .enterRecoveryOrResetBackup
        case .removeOtherCopies(let secret, let keys): self = .removeOtherCopies(secret, keys)
        case .dropStaleKeysAndReverify: self = .verifyThisDevice
        case .resumeOperation: self = .notYetAvailable(repair)
        }
    }

    /// The actions that perform the offer with the user's input: `recovery` is the entry of the default key (or, for the
    /// backup repairs, of the recovery or backup key), `otherKey` the entry of the key a secret is under, `choice` how a new
    /// recovery key is made. An offer whose input is missing, or one that needs none, has no action; the backup repairs
    /// also offer the reset.
    package func actions(recovery: RecoveryEntry?, otherKey: RecoveryEntry?, choice: RecoverySecretChoice?) -> [SecurityAction] {
        switch self {
        case .nothing, .waitForData, .notYetAvailable: []
        case .setUpRecovery: choice.map { [.setUpRecovery($0)] } ?? []
        case .storeHeldSecrets: recovery.map { [.storeHeldSecrets($0)] } ?? []
        case .reencryptUnderDefault(let secret, _): recovery.map { [.reencryptUnderDefault(defaultKey: $0, otherKey: otherKey, obtaining: secret)] } ?? []
        case .enterRecoveryOrResetBackup: (recovery.map { [SecurityAction.enterRecovery($0)] } ?? []) + [.resetBackup(recovery)]
        case .removeOtherCopies(let secret, let keys): [.removeOtherCopies(secret, keys)]
        case .verifyThisDevice: [.startVerification(.ownDevices)]
        }
    }
}
