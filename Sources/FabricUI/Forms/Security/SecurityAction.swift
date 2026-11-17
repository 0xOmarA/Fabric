package import FabricPresentation
package import FabricCore
package import FabricE2EE
package import FabricProtocol
package import Foundation

/// How the user wants a new recovery key made.
nonisolated package enum RecoverySecretChoice: Sendable, Equatable {
    /// A random key, shown once as a recovery key to keep.
    case randomKey
    /// A key derived from a passphrase the user chose.
    case passphrase(Passphrase)
}

/// What the user typed to unlock recovery.
nonisolated package enum RecoveryEntry: Sendable, Equatable {
    /// A recovery key, whitespace and line breaks ignored.
    case recoveryKey(RecoveryKeyText)
    /// The recovery passphrase.
    case passphrase(Passphrase)
}

/// Everything the security pane can start (ES 1.8.11, EI 1.34): one case per button, so a test can drive each of
/// them and the model can promise that each ends in a typed terminal state (EI E7, attack 15).
nonisolated package enum SecurityAction: Sendable, Equatable {
    /// Sets up recovery with a new key.
    case setUpRecovery(RecoverySecretChoice)
    /// Replaces the recovery key by a new one.
    case changeRecoveryKey(RecoverySecretChoice)
    /// Unlocks the account's secrets with the recovery key or passphrase.
    case enterRecovery(RecoveryEntry)
    /// Creates the cross-signing identity of an account that has none.
    case bootstrapCrossSigning
    /// Replaces the account's cross-signing identity and recovery key: other devices must verify again.
    case resetIdentity
    /// Turns on the server-side key backup.
    case enableBackup
    /// Turns off the server-side key backup: `m.key_backup` becomes `{enabled: false}` and nothing new is uploaded; the
    /// backup and its key stay where they are, so turning it on again picks the same backup up (EI 1.27).
    case disableBackup
    /// Replaces the server-side key backup by a new one: the old backup can no longer be used. The recovery key or
    /// passphrase the user entered unlocks the default key the new backup key is stored under (EI 1.27). Without it the
    /// new key stays on this Mac and the backup key copies in secret storage, which open no current version, are removed,
    /// so the recovery row asks for the recovery key until it is entered (EI 1.26 `backupKeyMissingFromSecretStorage`).
    case resetBackup(RecoveryEntry?)
    /// Resets the key backup after a reset that ended because the old backup holds keys this Mac could not restore: the
    /// user accepts losing `keysAtRisk` keys, the count the server named (EI 1.27, C73), and the entry is the reset's own.
    case resetBackupLosingKeys(RecoveryEntry?, keysAtRisk: Int64)
    /// Writes the room keys to a file protected by a passphrase.
    case exportKeys(destination: URL, passphrase: Passphrase)
    /// Reads room keys from a file.
    case importKeys(source: URL, passphrase: Passphrase)
    /// Asks another device or user to verify.
    case startVerification(VerificationTarget)
    /// Forgets that a user was verified.
    case withdrawVerification(UserId)
    /// Accepts the new identity of the own account after it changed elsewhere.
    case acknowledgeIdentityChange
    /// Writes the private keys this device holds into secret storage under the default key the entry unlocks: the repair
    /// of `crossSigningMissingFromSecretStorage` and `backupKeyMissingFromSecretStorage` (EI 1.26).
    case storeHeldSecrets(RecoveryEntry)
    /// Re-encrypts the held secrets under the default key `defaultKey` unlocks; `obtaining`, when this device does not hold
    /// it, is first obtained with `otherKey`, the key it is stored under (`adoptIdentity` for a cross-signing secret,
    /// `adoptBackupKey` for `m.megolm_backup.v1`): the repair of `secretEncryptedWithNonDefaultKey` (EI 1.26).
    case reencryptUnderDefault(defaultKey: RecoveryEntry, otherKey: RecoveryEntry?, obtaining: SecretName)
    /// Removes a secret's copies under keys other than the default: anyone holding one of those keys can no longer read it
    /// (EI 1.26 `secretAlsoEncryptedUnderOtherKeys`, after the user confirms).
    case removeOtherCopies(SecretName, [SecretStorageKeyId])
    /// Shows again the recovery key this Mac made and keeps until the person confirms they saved it
    /// (`IdentityOperations.keptRecoveryKey`).
    case showKeptRecoveryKey
    /// The person confirmed they saved this recovery key: this Mac forgets it, and the reminders stop.
    case confirmRecoveryKeySaved(RecoveryKeyText)

    /// Whether the action is the shown recovery key's own (showing the kept key again, confirming it saved), which may
    /// start while a key is shown (`SecurityActionModel.begin`).
    package var actsOnTheShownKey: Bool {
        switch self {
        case .showKeptRecoveryKey, .confirmRecoveryKeySaved: true
        default: false
        }
    }

    /// What the user loses when the action goes through; empty for actions that lose nothing.
    package var consequences: [SecurityConsequence] {
        switch self {
        case .resetIdentity: [.otherDevicesMustVerifyAgain, .recoveryKeyReplaced, .contactsSeeNewIdentity]
        case .resetBackup(.some): [.oldBackupUnusable]
        case .resetBackup(.none): [.oldBackupUnusable, .newBackupOnlyOnThisMac]
        case .resetBackupLosingKeys(.some, let count): [.oldBackupUnusable, .keysOnlyInOldBackupLost(count)]
        case .resetBackupLosingKeys(.none, let count): [.oldBackupUnusable, .keysOnlyInOldBackupLost(count), .newBackupOnlyOnThisMac]
        case .withdrawVerification(let user): [.userBecomesUnverified(user)]
        case .removeOtherCopies: [.otherKeysLoseAccess]
        case .disableBackup: [.newKeysNotBackedUp]
        case .setUpRecovery, .changeRecoveryKey, .enterRecovery, .bootstrapCrossSigning, .enableBackup, .exportKeys, .importKeys,
            .startVerification, .acknowledgeIdentityChange, .storeHeldSecrets, .reencryptUnderDefault, .showKeptRecoveryKey, .confirmRecoveryKeySaved:
            []
        }
    }

    /// Whether the user must confirm before it runs: exactly the actions that lose something (E7).
    package var needsConfirmation: Bool {
        !consequences.isEmpty
    }

    /// Whether the action's result still ends it after its deadline passed: an import runs in the account's runtime and
    /// goes on whatever the pane does, so the pane first says it is taking longer and then how it ended (second audit
    /// F8), as the timed-out sentence promises.
    package var showsLateResult: Bool {
        if case .importKeys = self {
            return true
        }
        return false
    }

    /// How long the user waits before the action ends in `timedOut`: every action has one, so none can spin
    /// forever (EI E7). Time spent on an interactive-authentication prompt does not count.
    package var deadline: Duration {
        switch self {
        case .setUpRecovery, .changeRecoveryKey, .bootstrapCrossSigning, .resetIdentity, .enableBackup, .disableBackup, .resetBackup,
            .resetBackupLosingKeys, .storeHeldSecrets, .reencryptUnderDefault, .removeOtherCopies:
            .seconds(120)
        case .enterRecovery: .seconds(60)
        case .exportKeys, .importKeys: .seconds(600)
        case .startVerification, .withdrawVerification, .acknowledgeIdentityChange, .showKeptRecoveryKey, .confirmRecoveryKeySaved: .seconds(30)
        }
    }
}

/// What a destructive action loses, named on its confirmation (EI E7).
nonisolated package enum SecurityConsequence: Sendable, Equatable {
    /// Every other device of the account must be verified again.
    case otherDevicesMustVerifyAgain
    /// The current recovery key stops working.
    case recoveryKeyReplaced
    /// People who verified the account see its identity change.
    case contactsSeeNewIdentity
    /// Keys backed up so far can no longer be restored from the old backup.
    case oldBackupUnusable
    /// Reset without the recovery key: only this Mac holds the new backup's key until the user enters the recovery key.
    case newBackupOnlyOnThisMac
    /// This many keys are only in the old backup, which this Mac could not restore: they are lost with it.
    case keysOnlyInOldBackupLost(Int64)
    /// This user is no longer marked verified.
    case userBecomesUnverified(UserId)
    /// Whoever holds one of the other keys can no longer read the secret.
    case otherKeysLoseAccess
    /// New message keys are no longer backed up: a device signed in later cannot read the messages they unlock.
    case newKeysNotBackedUp
}

extension SecurityAction {
    /// The account action the button takes, which the account's capabilities may withhold (ES 1.4.7: a guest has no
    /// cross-signing, recovery or key backup, and keeps key export, import and verifying other people's devices).
    package var accountAction: AccountAction {
        switch self {
        case .setUpRecovery, .changeRecoveryKey, .enterRecovery, .enableBackup, .disableBackup, .resetBackup, .resetBackupLosingKeys, .storeHeldSecrets,
            .reencryptUnderDefault, .removeOtherCopies, .showKeptRecoveryKey, .confirmRecoveryKeySaved:
            .recoveryAndBackup
        case .bootstrapCrossSigning, .resetIdentity: .crossSigning
        case .exportKeys: .exportKeys
        case .importKeys: .importKeys
        case .startVerification, .withdrawVerification, .acknowledgeIdentityChange: .verifyOtherDevice
        }
    }
}
