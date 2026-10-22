package import FabricPresentation
package import FabricCore
package import FabricE2EE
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
    /// Replaces the server-side key backup by a new one: the old backup can no longer be used.
    case resetBackup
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

    /// What the user loses when the action goes through; empty for actions that lose nothing.
    package var consequences: [SecurityConsequence] {
        switch self {
        case .resetIdentity: [.otherDevicesMustVerifyAgain, .recoveryKeyReplaced, .contactsSeeNewIdentity]
        case .resetBackup: [.oldBackupUnusable]
        case .withdrawVerification(let user): [.userBecomesUnverified(user)]
        case .setUpRecovery, .changeRecoveryKey, .enterRecovery, .bootstrapCrossSigning, .enableBackup, .exportKeys, .importKeys,
            .startVerification, .acknowledgeIdentityChange:
            []
        }
    }

    /// Whether the user must confirm before it runs: exactly the actions that lose something (E7).
    package var needsConfirmation: Bool {
        !consequences.isEmpty
    }

    /// How long the user waits before the action ends in `timedOut`: every action has one, so none can spin
    /// forever (EI E7). Time spent on an interactive-authentication prompt does not count.
    package var deadline: Duration {
        switch self {
        case .setUpRecovery, .changeRecoveryKey, .bootstrapCrossSigning, .resetIdentity, .enableBackup, .resetBackup: .seconds(120)
        case .enterRecovery: .seconds(60)
        case .exportKeys, .importKeys: .seconds(600)
        case .startVerification, .withdrawVerification, .acknowledgeIdentityChange: .seconds(30)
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
    /// This user is no longer marked verified.
    case userBecomesUnverified(UserId)
}

extension SecurityAction {
    /// The account action the button takes, which the account's capabilities may withhold (ES 1.4.7: a guest has no
    /// cross-signing, recovery or key backup, and keeps key export, import and verifying other people's devices).
    package var accountAction: AccountAction {
        switch self {
        case .setUpRecovery, .changeRecoveryKey, .enterRecovery, .enableBackup, .resetBackup: .recoveryAndBackup
        case .bootstrapCrossSigning, .resetIdentity: .crossSigning
        case .exportKeys: .exportKeys
        case .importKeys: .importKeys
        case .startVerification, .withdrawVerification, .acknowledgeIdentityChange: .verifyOtherDevice
        }
    }
}
