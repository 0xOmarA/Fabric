import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import Testing

/// The configuration verdict as a pure function (EI 1.26, C71): each configuration yields its one verdict and
/// that verdict's one repair, and the checks run in the order that puts the repair that must come first first.
struct ConfigurationVerdictTests {
    /// Every row of EI 1.26's table, built as a configuration value: the verdict and the repair are the table's.
    @Test func everyConfigurationYieldsItsVerdictAndRepair() throws {
        // Arrange
        let fixture = try VerdictFixture()
        let cases: [VerdictCase] = [
            VerdictCase(fixture.consistent.with(load: .loading), .loading, .wait),
            VerdictCase(fixture.consistent, .consistent, ConfigurationRepair.none),
            VerdictCase(fixture.consistent.with(defaultKey: .none), .noSecretStorage, .setupRecovery),
            VerdictCase(fixture.consistent.with(entries: [.crossSigningSelfSigning: []]), .crossSigningMissingFromSecretStorage, .storeHeldSecrets),
            VerdictCase(
                fixture.consistent.with(entries: [.crossSigningMaster: [fixture.old]]), .secretEncryptedWithNonDefaultKey(.crossSigningMaster, fixture.old),
                .reencryptUnderDefault(obtaining: .crossSigningMaster, from: fixture.old)),
            VerdictCase(
                fixture.consistent.with(entries: [.crossSigningUserSigning: [fixture.current, fixture.old]]),
                .secretAlsoEncryptedUnderOtherKeys(.crossSigningUserSigning, [fixture.old]), .removeOtherCopies(.crossSigningUserSigning, [fixture.old])),
            VerdictCase(
                fixture.consistent.with(held: [.master: fixture.otherKey]), .privateKeysMismatchPublished([.master]), .dropStaleKeysAndReverify([.master])),
            VerdictCase(
                fixture.consistent.with(held: [.master: fixture.otherKey]).with(unpublished: .pending(fixture.operation)),
                .publicKeysNotPublished(fixture.operation), .resumeOperation(fixture.operation)),
            VerdictCase(fixture.consistent.with(entries: [.megolmBackupV1: []]), .backupKeyMissingFromSecretStorage, .storeHeldSecrets),
            VerdictCase(fixture.consistent.with(held: [.backupDecryption: fixture.otherKey]), .backupKeyMismatchesBackupVersion, .adoptBackupKeyOrResetBackup),
            VerdictCase(fixture.consistent.with(held: [:], dropping: .backupDecryption), .backupKeyNotHeld, .adoptBackupKeyOrResetBackup),
            VerdictCase(
                fixture.consistent.with(held: [:], dropping: .backupDecryption).with(entries: [.megolmBackupV1: []]), .backupKeyNotHeld,
                .adoptBackupKeyOrResetBackup),
            VerdictCase(fixture.consistent.with(standing: .untrusted, held: [:], dropping: .backupDecryption), .backupUntrusted, .enterRecoveryKeyOrResetBackup),
            VerdictCase(fixture.consistent.with(preference: .disabled), .backupDisabledByPreference, ConfigurationRepair.none),
            VerdictCase(fixture.consistent.with(backup: .unusable(fixture.unusable)), .backupUntrusted, .enterRecoveryKeyOrResetBackup),
            VerdictCase(
                fixture.consistent.with(backup: .unusable(fixture.unusable)).with(preference: .disabled), .backupDisabledByPreference,
                ConfigurationRepair.none),
        ]

        // Act
        let verdicts = cases.map { CryptoConfigurationVerdict.judge($0.configuration) }

        // Assert
        #expect(verdicts == cases.map(\.verdict))
        #expect(verdicts.map(\.repair) == cases.map(\.repair))
    }

    /// A configuration with several defects reports the one whose repair must come first: a key mismatch before
    /// missing secret storage, missing secret storage before the backup, the backup before extra copies.
    @Test func severalDefectsReportTheFirstRepairFirst() throws {
        // Arrange
        let fixture = try VerdictFixture()
        let mismatchAndNoStorage = fixture.consistent.with(held: [.selfSigning: fixture.otherKey]).with(defaultKey: .none)
        let noStorageAndUntrusted = fixture.consistent.with(defaultKey: .none).with(standing: .untrusted, held: [:], dropping: .backupDecryption)
        let untrustedAndCopies = fixture.consistent.with(standing: .untrusted, held: [:], dropping: .backupDecryption)
            .with(entries: [.crossSigningMaster: [fixture.current, fixture.old]])

        // Act
        let first = CryptoConfigurationVerdict.judge(mismatchAndNoStorage)
        let second = CryptoConfigurationVerdict.judge(noStorageAndUntrusted)
        let third = CryptoConfigurationVerdict.judge(untrustedAndCopies)

        // Assert
        #expect(first == .privateKeysMismatchPublished([.selfSigning]))
        #expect(second == .noSecretStorage)
        #expect(third == .backupUntrusted)
    }

    /// A device that holds no cross-signing key and an account without a backup is consistent once secret storage
    /// holds every secret under the default key: holding nothing is not a mismatch, and no backup is nothing to
    /// trust.
    @Test func holdingNoKeysWithoutBackupIsConsistent() throws {
        // Arrange
        let fixture = try VerdictFixture()
        let configuration = fixture.consistent.with(held: [:], dropping: .master).with(held: [:], dropping: .selfSigning)
            .with(held: [:], dropping: .userSigning).with(held: [:], dropping: .backupDecryption).withoutBackup()

        // Act
        let verdict = CryptoConfigurationVerdict.judge(configuration)

        // Assert
        #expect(verdict == .consistent)
    }
}

/// One row: a configuration, its verdict and its repair.
private struct VerdictCase {
    /// The configuration.
    let configuration: AccountCryptoConfiguration
    /// The verdict.
    let verdict: CryptoConfigurationVerdict
    /// The repair.
    let repair: ConfigurationRepair

    /// A row from its parts.
    init(_ configuration: AccountCryptoConfiguration, _ verdict: CryptoConfigurationVerdict, _ repair: ConfigurationRepair) {
        self.configuration = configuration
        self.verdict = verdict
        self.repair = repair
    }
}

/// A consistent configuration and the values the rows change it with.
private struct VerdictFixture {
    /// The default key.
    let current: SecretStorageKeyId
    /// Another key.
    let old: SecretStorageKeyId
    /// A public key no held key matches.
    let otherKey: [UInt8]
    /// An operation ID.
    let operation: IntentID
    /// A version whose `auth_data` Fabric cannot read (the audit's Y-1).
    let unusable: BackupVersionID
    /// A consistent configuration: every secret under the default only, held keys published, backup trusted.
    let consistent: AccountCryptoConfiguration

    /// The fixture.
    init() throws {
        current = try SecretStorageKeyId("current")
        old = try SecretStorageKeyId("old")
        otherKey = Array(repeating: 9, count: 32)
        operation = try IntentID(bytes: Array(repeating: 1, count: 16))
        unusable = try BackupVersionID("2")
        let published: [CrossSigningRole: [UInt8]] = [.master: Array(repeating: 1, count: 32), .selfSigning: Array(repeating: 2, count: 32), .userSigning: Array(repeating: 3, count: 32)]
        let backupKey: [UInt8] = Array(repeating: 4, count: 32)
        let held: [PrivateKeyUsage: [UInt8]] = [
            .master: Array(repeating: 1, count: 32), .selfSigning: Array(repeating: 2, count: 32), .userSigning: Array(repeating: 3, count: 32),
            .backupDecryption: backupKey,
        ]
        let version = HeldBackupVersion(
            version: try BackupVersionID("1"), authData: BackupAuthData(publicKey: Base64.encode(backupKey)), generation: 1)
        consistent = AccountCryptoConfiguration(
            load: .loaded, secretStorage: Self.storage(default: .key(current), entries: [:], current: current), published: published, held: held,
            unpublished: .nothingPending, backup: .version(version, .signedByMaster), preference: .enabled)
    }

    /// Secret storage naming `pointer`, every held secret under `current` unless `entries` says otherwise.
    static func storage(default pointer: DefaultKeyRead, entries: [SecretName: [SecretStorageKeyId]], current: SecretStorageKeyId) -> SecretStorageContents {
        let copy = EncryptedSecret(keyId: current.rawValue, iv: "AAAAAAAAAAAAAAAAAAAAAA", ciphertext: "AA", mac: "AA")
        var secrets: [SecretName: SecretEntries] = [:]
        for secret in SecretName.held {
            let ids = entries[secret] ?? [current]
            secrets[secret] = SecretEntries(entries: Dictionary(uniqueKeysWithValues: ids.map { ($0, SecretEntryRead.copy(copy)) }))
        }
        let description = SecretStorageKeyDescription(algorithm: .aesHmacSha2V1)
        return SecretStorageContents(defaultKey: pointer, descriptions: [current: .described(description)], secrets: secrets)
    }
}

/// Changed copies of a configuration.
extension AccountCryptoConfiguration {
    /// With `load`.
    fileprivate func with(load: ConfigurationLoad) -> AccountCryptoConfiguration {
        AccountCryptoConfiguration(
            load: load, secretStorage: secretStorage, published: published, held: held, unpublished: unpublished, backup: backup, preference: preference)
    }

    /// With the default pointer replaced.
    fileprivate func with(defaultKey: DefaultKeyRead) -> AccountCryptoConfiguration {
        let changed = SecretStorageContents(defaultKey: defaultKey, descriptions: secretStorage.descriptions, secrets: secretStorage.secrets)
        return AccountCryptoConfiguration(
            load: load, secretStorage: changed, published: published, held: held, unpublished: unpublished, backup: backup, preference: preference)
    }

    /// With some secrets' key IDs replaced.
    fileprivate func with(entries: [SecretName: [SecretStorageKeyId]]) -> AccountCryptoConfiguration {
        var secrets = secretStorage.secrets
        for (secret, ids) in entries {
            let copy = EncryptedSecret(keyId: "", iv: "AAAAAAAAAAAAAAAAAAAAAA", ciphertext: "AA", mac: "AA")
            secrets[secret] = SecretEntries(entries: Dictionary(uniqueKeysWithValues: ids.map { ($0, SecretEntryRead.copy(copy)) }))
        }
        let changed = SecretStorageContents(defaultKey: secretStorage.defaultKey, descriptions: secretStorage.descriptions, secrets: secrets)
        return AccountCryptoConfiguration(
            load: load, secretStorage: changed, published: published, held: held, unpublished: unpublished, backup: backup, preference: preference)
    }

    /// With some held public keys replaced and one usage dropped.
    fileprivate func with(held changes: [PrivateKeyUsage: [UInt8]], dropping usage: PrivateKeyUsage? = nil) -> AccountCryptoConfiguration {
        var keys = held.merging(changes) { $1 }
        if let usage {
            keys[usage] = nil
        }
        return AccountCryptoConfiguration(
            load: load, secretStorage: secretStorage, published: published, held: keys, unpublished: unpublished, backup: backup, preference: preference)
    }

    /// With the backup's standing replaced (and held keys changed).
    fileprivate func with(standing: BackupVersionStanding, held changes: [PrivateKeyUsage: [UInt8]], dropping usage: PrivateKeyUsage)
        -> AccountCryptoConfiguration
    {
        let changedBackup: BackupConfiguration =
            switch backup {
            case .version(let version, _): .version(version, standing)
            case .notRead, .absent, .unusable: backup
            }
        let changed = with(held: changes, dropping: usage)
        return AccountCryptoConfiguration(
            load: load, secretStorage: secretStorage, published: published, held: changed.held, unpublished: unpublished, backup: changedBackup,
            preference: preference)
    }

    /// With an operation's unpublished identity.
    fileprivate func with(unpublished: UnpublishedIdentity) -> AccountCryptoConfiguration {
        AccountCryptoConfiguration(
            load: load, secretStorage: secretStorage, published: published, held: held, unpublished: unpublished, backup: backup, preference: preference)
    }

    /// With the server's backup replaced.
    fileprivate func with(backup: BackupConfiguration) -> AccountCryptoConfiguration {
        AccountCryptoConfiguration(
            load: load, secretStorage: secretStorage, published: published, held: held, unpublished: unpublished, backup: backup, preference: preference)
    }

    /// With `m.key_backup` replaced.
    fileprivate func with(preference: BackupPreferenceRead) -> AccountCryptoConfiguration {
        AccountCryptoConfiguration(
            load: load, secretStorage: secretStorage, published: published, held: held, unpublished: unpublished, backup: backup, preference: preference)
    }

    /// Without a backup version, and without `m.megolm_backup.v1`.
    fileprivate func withoutBackup() -> AccountCryptoConfiguration {
        var secrets = secretStorage.secrets
        secrets[.megolmBackupV1] = nil
        let changed = SecretStorageContents(defaultKey: secretStorage.defaultKey, descriptions: secretStorage.descriptions, secrets: secrets)
        return AccountCryptoConfiguration(
            load: load, secretStorage: changed, published: published, held: held, unpublished: unpublished, backup: .absent, preference: .unset)
    }
}
