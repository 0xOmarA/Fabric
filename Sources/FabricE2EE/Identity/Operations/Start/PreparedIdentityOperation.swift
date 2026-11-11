package import FabricCore
package import FabricCrypto
package import FabricProtocol

/// An identity operation ready to start (EI 1.28 step 1): its kind and the secrets it generated or was given,
/// built outside any transaction because key generation and passphrase derivation are CPU-bound (500,000
/// PBKDF2 iterations cost 153 ms here, EI B1), then committed sealed by `IdentityOperations.start` together
/// with the intent.
///
/// Unloggable: it holds the material.
///
/// An operation that makes a new secret-storage key N (`setupRecovery`, `changeRecoveryKey` to a new key,
/// `resetIdentity`) chooses N's key ID here too, so `madeKey` is N with its ID before the operation writes anything:
/// the key that becomes the default when the operation succeeds, usable at once without waiting for sync to bring the
/// new default back.
///
/// ```swift
/// let prepared = try PreparedIdentityOperation.setupRecovery(.random)
/// show(prepared.recoveryKey)                        // the new recovery key, shown once
/// try identityOperations.start(prepared, in: &txn)
/// keep(prepared.madeKey)                            // once it succeeded: the new default key
/// ```
package struct PreparedIdentityOperation: Sendable, CustomReflectable {
    /// The operation.
    package let kind: IdentityOperationKind
    /// Its sealed-to-be material.
    let material: OperationMaterial
    /// The key every secret write goes under: the default key the user entered, or the new key N the operation makes.
    let target: SecretStorageKeyId?
    /// The recovery key to show the user once, for an operation that made a random key.
    package let recoveryKey: RecoveryKeyText?
    /// The new secret-storage key N and its key ID, for an operation that makes one: the default key once it succeeded.
    package let madeKey: UnlockedSecretStorageKey?

    /// An operation from its parts; `made` is the new key it makes, which every secret write goes under.
    private init(
        kind: IdentityOperationKind, material: OperationMaterial, target: SecretStorageKeyId?, recoveryKey: RecoveryKeyText?,
        made: UnlockedSecretStorageKey? = nil
    ) {
        self.kind = kind
        self.material = material
        self.target = made?.keyId ?? target
        self.recoveryKey = recoveryKey
        madeKey = made
    }

    /// `bootstrapCrossSigning`: three new cross-signing keys.
    package static func bootstrapCrossSigning() throws(OperationPreparationError) -> PreparedIdentityOperation {
        PreparedIdentityOperation(kind: .bootstrapCrossSigning, material: .crossSigning(try seeds()), target: nil, recoveryKey: nil)
    }

    /// `resetIdentity`: three new cross-signing keys and a new random secret-storage key N, whose recovery key
    /// the completion sheet shows.
    package static func resetIdentity() throws(OperationPreparationError) -> PreparedIdentityOperation {
        let key = SecretStorageKey.generate()
        return PreparedIdentityOperation(
            kind: .resetIdentity, material: .reset(try seeds(), key), target: nil, recoveryKey: key.recoveryKey,
            made: UnlockedSecretStorageKey(keyId: SecretStorageKeyId.generate(), key: key))
    }

    /// `setupRecovery`: a new secret-storage key, random or derived from the passphrase.
    package static func setupRecovery(_ secret: NewRecoverySecret) throws(OperationPreparationError) -> PreparedIdentityOperation {
        let made = try make(secret)
        return PreparedIdentityOperation(
            kind: .setupRecovery(made.choice), material: .secretStorageKey(made.key), target: nil, recoveryKey: made.shown, made: made.unlocked)
    }

    /// `changeRecoveryKey` to a new key.
    package static func changeRecoveryKey(to secret: NewRecoverySecret) throws(OperationPreparationError) -> PreparedIdentityOperation {
        let made = try make(secret)
        return PreparedIdentityOperation(
            kind: .changeRecoveryKey(.newKey(made.choice)), material: .secretStorageKey(made.key), target: nil, recoveryKey: made.shown,
            made: made.unlocked)
    }

    /// `changeRecoveryKey` to the current default key the user entered: every held secret re-encrypted under
    /// it (EI 1.26 repairs).
    package static func reencryptUnderDefault(_ unlocked: UnlockedSecretStorageKey) -> PreparedIdentityOperation {
        PreparedIdentityOperation(
            kind: .changeRecoveryKey(.currentDefault), material: .secretStorageKey(unlocked.key), target: unlocked.keyId, recoveryKey: nil)
    }

    /// `adoptIdentity` with the key the user's input unlocked.
    package static func adoptIdentity(_ unlocked: UnlockedSecretStorageKey) -> PreparedIdentityOperation {
        PreparedIdentityOperation(kind: .adoptIdentity, material: .secretStorageKey(unlocked.key), target: unlocked.keyId, recoveryKey: nil)
    }

    /// `adoptBackupKey` with the key the user's input unlocked: only the backup key in `m.megolm_backup.v1` under it is
    /// read, and kept when it opens the current version.
    package static func adoptBackupKey(_ unlocked: UnlockedSecretStorageKey) -> PreparedIdentityOperation {
        PreparedIdentityOperation(kind: .adoptBackupKey, material: .secretStorageKey(unlocked.key), target: unlocked.keyId, recoveryKey: nil)
    }

    /// `enableBackup`: a new backup key, written under the default key when the user entered it.
    package static func enableBackup(defaultKey: UnlockedSecretStorageKey?) throws(OperationPreparationError) -> PreparedIdentityOperation {
        PreparedIdentityOperation(
            kind: .enableBackup, material: .backup(try backupKey(), access(defaultKey)), target: defaultKey?.keyId, recoveryKey: nil)
    }

    /// `disableBackup`: `m.key_backup` set to `{enabled: false}`; it needs no key and generates nothing.
    package static func disableBackup() -> PreparedIdentityOperation {
        PreparedIdentityOperation(kind: .disableBackup, material: .empty, target: nil, recoveryKey: nil)
    }

    /// `resetBackup` with the user's consent rule, writing the new key under the default key when entered.
    package static func resetBackup(_ consent: BackupResetConsent, defaultKey: UnlockedSecretStorageKey?) throws(OperationPreparationError)
        -> PreparedIdentityOperation
    {
        PreparedIdentityOperation(
            kind: .resetBackup(consent), material: .backup(try backupKey(), access(defaultKey)), target: defaultKey?.keyId, recoveryKey: nil)
    }

    /// "Remove the other copies" of `secret` (no key needed).
    package static func removeOtherCopies(of secret: SecretName, under keyIds: [SecretStorageKeyId]) -> PreparedIdentityOperation {
        PreparedIdentityOperation(kind: .removeOtherCopies(secret, keyIds.sorted()), material: .empty, target: nil, recoveryKey: nil)
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }

    /// Three fresh cross-signing seeds.
    private static func seeds() throws(OperationPreparationError) -> CrossSigningSeeds {
        do {
            return try CrossSigningSeeds.generate()
        } catch {
            throw .keyGenerationFailed
        }
    }

    /// A fresh backup private key.
    private static func backupKey() throws(OperationPreparationError) -> PrivateKeyMaterial {
        do {
            return try PrivateKeyMaterial(try BackupPrivateKey.generate().key.secret)
        } catch {
            throw .keyGenerationFailed
        }
    }

    /// The default key as material.
    private static func access(_ unlocked: UnlockedSecretStorageKey?) -> SecretStorageAccess {
        unlocked.map { .key($0.key) } ?? .notEntered
    }

    /// A new secret-storage key from the user's choice.
    private static func make(_ secret: NewRecoverySecret) throws(OperationPreparationError) -> MadeKey {
        switch secret {
        case .random:
            let key = SecretStorageKey.generate()
            return MadeKey(key: key, choice: .random, shown: key.recoveryKey)
        case .passphrase(let passphrase):
            var generator = SystemRandomNumberGenerator()
            let parameters = FabricCrypto.SecretStoragePassphrase.generate(using: &generator)
            do {
                return MadeKey(key: try SecretStorageKey.derive(from: passphrase, parameters: parameters), choice: .passphrase(PassphraseParameters(parameters)), shown: nil)
            } catch {
                throw .keyGenerationFailed
            }
        }
    }
}

/// How the user wants a new secret-storage key made.
package enum NewRecoverySecret: Sendable {
    /// A random key, shown once as a recovery key.
    case random
    /// A key derived from this passphrase.
    case passphrase(Passphrase)
}

/// A new key with its description choice and the recovery key to show, when random.
private struct MadeKey {
    /// The key.
    let key: SecretStorageKey
    /// What its description records.
    let choice: RecoveryKeyChoice
    /// The recovery key to show.
    let shown: RecoveryKeyText?
    /// Its key ID, chosen with it.
    let id = SecretStorageKeyId.generate()

    /// The key with its ID.
    var unlocked: UnlockedSecretStorageKey {
        UnlockedSecretStorageKey(keyId: id, key: key)
    }
}

/// Why an operation could not be prepared.
package enum OperationPreparationError: Error, Sendable, Equatable {
    /// The system's random source or a derivation failed.
    case keyGenerationFailed
}
