package import FabricProtocol
package import FabricStore

/// The account crypto configuration verdict (EI 1.26, C71): one value per configuration, each with exactly one
/// repair, computed by one pure function so the detector and the repair can never drift apart
/// (element-web#29164).
///
/// The checks run in a fixed order, so a configuration with several defects reports the one whose repair must
/// come first (a key mismatch before secret storage, secret storage before the backup), and the next read after
/// that repair reports the next. Secrets are judged structurally: the secret-storage key is never persisted, so
/// "the default key decrypts every held secret" means every secret has a copy under the default key ID.
///
/// ```swift
/// let verdict = CryptoConfigurationVerdict.judge(configuration)
/// show(verdict, repair: verdict.repair)
/// ```
package enum CryptoConfigurationVerdict: Sendable, Equatable {
    /// Own keys or secret-storage data not loaded.
    case loading
    /// The default key holds every secret, no secret has another copy, the published keys are the held ones,
    /// and the backup (when enabled) is trusted with its key held.
    case consistent
    /// No usable default key.
    case noSecretStorage
    /// A secret has copies, but none under the default key: this one is under that key.
    case secretEncryptedWithNonDefaultKey(SecretName, SecretStorageKeyId)
    /// A default key exists but a cross-signing secret has no copy at all.
    case crossSigningMissingFromSecretStorage
    /// Backup is enabled and `m.megolm_backup.v1` has no copy.
    case backupKeyMissingFromSecretStorage
    /// The held backup key does not derive the version's public key.
    case backupKeyMismatchesBackupVersion
    /// Backup is enabled and its version is trusted, but this device holds no key that opens it: it can neither restore
    /// nor back up (a key in `m.megolm_backup.v1` that opens no current version is never adopted, EI 1.26).
    case backupKeyNotHeld
    /// Held private keys are not the published ones because publication never completed.
    case publicKeysNotPublished(IntentID)
    /// Held private keys differ from the published ones (a reset elsewhere).
    case privateKeysMismatchPublished([PrivateKeyUsage])
    /// A secret has copies under key IDs other than the default; anyone holding such a key can read them.
    case secretAlsoEncryptedUnderOtherKeys(SecretName, [SecretStorageKeyId])
    /// The server's backup is neither signed by a trusted key nor matched by a held key, or its public key cannot be read.
    case backupUntrusted
    /// `m.key_backup.enabled` is false.
    case backupDisabledByPreference

    /// The one repair of the verdict.
    package var repair: ConfigurationRepair {
        switch self {
        case .loading: .wait
        case .consistent, .backupDisabledByPreference: .none
        case .noSecretStorage: .setupRecovery
        case .secretEncryptedWithNonDefaultKey(let secret, let key): .reencryptUnderDefault(obtaining: secret, from: key)
        case .crossSigningMissingFromSecretStorage, .backupKeyMissingFromSecretStorage: .storeHeldSecrets
        case .backupKeyMismatchesBackupVersion, .backupKeyNotHeld: .adoptBackupKeyOrResetBackup
        case .publicKeysNotPublished(let operation): .resumeOperation(operation)
        case .privateKeysMismatchPublished(let usages): .dropStaleKeysAndReverify(usages)
        case .secretAlsoEncryptedUnderOtherKeys(let secret, let keys): .removeOtherCopies(secret, keys)
        case .backupUntrusted: .enterRecoveryKeyOrResetBackup
        }
    }

    /// Judges `configuration`.
    package static func judge(_ configuration: AccountCryptoConfiguration) -> CryptoConfigurationVerdict {
        guard case .loaded = configuration.load else {
            return .loading
        }
        if let identity = identityVerdict(configuration) {
            return identity
        }
        let contents = configuration.secretStorage
        guard case .key(let defaultId) = contents.defaultKey, case .described = contents.descriptions[defaultId] else {
            return .noSecretStorage
        }
        if SecretName.crossSigning.contains(where: { contents.entries(of: $0).entries.isEmpty }) {
            return .crossSigningMissingFromSecretStorage
        }
        for secret in SecretName.held {
            let entries = contents.entries(of: secret)
            if let other = entries.keyIds.first, !entries.contains(defaultId) {
                return .secretEncryptedWithNonDefaultKey(secret, other)
            }
        }
        if let backup = backupVerdict(configuration) {
            return backup
        }
        for secret in SecretName.held {
            let others = contents.entries(of: secret).keyIds.filter { $0 != defaultId }
            if !others.isEmpty {
                return .secretAlsoEncryptedUnderOtherKeys(secret, others)
            }
        }
        if case .disabled = configuration.preference {
            return .backupDisabledByPreference
        }
        return .consistent
    }

    /// The verdict about held and published cross-signing keys, when there is one to report.
    private static func identityVerdict(_ configuration: AccountCryptoConfiguration) -> CryptoConfigurationVerdict? {
        let mismatched = CrossSigningRole.allCases.compactMap { role -> PrivateKeyUsage? in
            guard let held = configuration.held[role.privateKeyUsage], held != configuration.published[role] else {
                return nil
            }
            return role.privateKeyUsage
        }
        guard !mismatched.isEmpty else {
            return nil
        }
        switch configuration.unpublished {
        case .pending(let operation): return .publicKeysNotPublished(operation)
        case .nothingPending: return .privateKeysMismatchPublished(mismatched)
        }
    }

    /// The verdict about the backup, when backup is enabled and something about it is wrong: `consistent` needs the
    /// version trusted and its key held, so a trusted version this device holds no key for is `backupKeyNotHeld`, never
    /// `consistent` (a copy in `m.megolm_backup.v1` exists, but it may open no current version).
    private static func backupVerdict(_ configuration: AccountCryptoConfiguration) -> CryptoConfigurationVerdict? {
        guard configuration.preference != .disabled else {
            return nil
        }
        if case .unusable = configuration.backup {
            // Neither signed nor matched by any key: its public key cannot be read (the audit's Y-1). Resetting the backup
            // replaces it.
            return .backupUntrusted
        }
        guard case .version(let version, let standing) = configuration.backup else {
            return nil
        }
        let heldBackup: HeldKey = configuration.held[.backupDecryption].map { .held($0) } ?? .notHeld
        if case .held = heldBackup, !BackupStandingEvaluation.heldMatches(version.authData, heldBackup) {
            return .backupKeyMismatchesBackupVersion
        }
        if case .untrusted = standing {
            return .backupUntrusted
        }
        if case .notHeld = heldBackup {
            return .backupKeyNotHeld
        }
        if configuration.secretStorage.entries(of: .megolmBackupV1).entries.isEmpty {
            return .backupKeyMissingFromSecretStorage
        }
        return nil
    }
}

/// The one repair of a verdict (EI 1.26), which the settings sheet offers and the identity operations perform.
package enum ConfigurationRepair: Sendable, Equatable {
    /// Wait for the data to load.
    case wait
    /// Nothing to repair.
    case none
    /// `setupRecovery` (EI 1.28).
    case setupRecovery
    /// `changeRecoveryKey(.currentDefault)` with the user's default key, re-encrypting every held secret; for a
    /// secret this device does not hold, entering the key it is under first obtains it (`adoptIdentity` for a
    /// cross-signing secret, `adoptBackupKey` for `m.megolm_backup.v1`). For `m.megolm_backup.v1`, `resetBackup` with
    /// consent is the way out when that key is lost (EI 1.28 step 12 c).
    case reencryptUnderDefault(obtaining: SecretName, from: SecretStorageKeyId)
    /// `changeRecoveryKey(.currentDefault)` with the user's default key: the held private keys written under it.
    case storeHeldSecrets
    /// `adoptIdentity` with the user's key (the backup key from secret storage), or `resetBackup` with consent: the repair
    /// of `backupKeyMismatchesBackupVersion` and `backupKeyNotHeld`.
    case adoptBackupKeyOrResetBackup
    /// Resume the identity operation that generated the keys.
    case resumeOperation(IntentID)
    /// Drop the stale private keys (they are useless) and verify this device again.
    case dropStaleKeysAndReverify([PrivateKeyUsage])
    /// "Remove the other copies": `removeOtherCopies` after the user confirms (no key needed).
    case removeOtherCopies(SecretName, [SecretStorageKeyId])
    /// Enter the recovery key (a key match makes the version trusted), or `resetBackup` with consent.
    case enterRecoveryKeyOrResetBackup
}
