package import FabricAPI
internal import FabricCore
package import FabricStore

/// The account's crypto configuration as one value (EI 1.26, C71): the default key, the key descriptions, which
/// key IDs encrypt each secret, the published cross-signing keys, the locally held private keys and their
/// public halves, the backup version and its standing, and `m.key_backup`, all read from one snapshot.
///
/// The verdict (`CryptoConfigurationVerdict.judge`) is a pure function of this value, so the "key storage"
/// state the UI shows and every repair come from the same inputs, and after a repair the same function runs
/// again on a fresh read.
///
/// ```swift
/// let configuration = try AccountCryptoConfiguration.read(for: own, secretStorage: .loaded, in: snapshot)
/// let verdict = CryptoConfigurationVerdict.judge(configuration)
/// ```
package struct AccountCryptoConfiguration: Sendable, Equatable {
    /// Whether the inputs are loaded.
    package let load: ConfigurationLoad
    /// Secret storage's account data.
    package let secretStorage: SecretStorageContents
    /// The valid published cross-signing public keys, by role.
    package let published: [CrossSigningRole: [UInt8]]
    /// The public halves of the private keys this device holds, by usage.
    package let held: [PrivateKeyUsage: [UInt8]]
    /// Whether an identity operation holds generated keys not yet confirmed published.
    package let unpublished: UnpublishedIdentity
    /// The server's backup as last read, with its standing.
    package let backup: BackupConfiguration
    /// `m.key_backup`.
    package let preference: BackupPreferenceRead

    /// A configuration from its parts.
    package init(
        load: ConfigurationLoad, secretStorage: SecretStorageContents, published: [CrossSigningRole: [UInt8]],
        held: [PrivateKeyUsage: [UInt8]], unpublished: UnpublishedIdentity, backup: BackupConfiguration, preference: BackupPreferenceRead
    ) {
        self.load = load
        self.secretStorage = secretStorage
        self.published = published
        self.held = held
        self.unpublished = unpublished
        self.backup = backup
        self.preference = preference
    }

    /// Reads the configuration of `own`'s account; `secretStorage` is DC's report on whether the account data
    /// is loaded (the same input `OwnIdentityState.loading` waits on).
    package static func read<Source: TrustSource & ~Copyable>(
        for own: OwnDevice, secretStorage: SecretStorageLoad, in source: borrowing Source
    ) throws(StoreFailure) -> AccountCryptoConfiguration {
        var published: [CrossSigningRole: [UInt8]] = [:]
        var ownListLoaded = false
        if case .interned(let nid) = try source.lookup(own.user) {
            if case .found(let tracked) = try TrackedUserStore.user(nid, in: source), tracked.listState != .neverQueried {
                ownListLoaded = true
            }
            for role in CrossSigningRole.allCases {
                if case .found(let key) = try CrossSigningKeys.key(role, of: nid, in: source), key.validity == .valid {
                    published[role] = key.publicKey
                }
            }
        }
        var held: [PrivateKeyUsage: [UInt8]] = [:]
        for usage in PrivateKeyUsage.allCases {
            if case .found(let key) = try PrivateKeyStore.key(usage, in: source) {
                held[usage] = key.publicKey
            }
        }
        let heldBackup: HeldKey = held[.backupDecryption].map { .held($0) } ?? .notHeld
        let backup: BackupConfiguration =
            switch try BackupVersionReading.current(in: source) {
            case .notRead: .notRead
            case .absent: .absent
            case .unusable(let version): .unusable(version)
            case .known(let version):
                .version(
                    version,
                    try BackupStandingEvaluation.standing(of: version.authData, own: own, heldBackupKey: heldBackup, in: source))
            }
        let load: ConfigurationLoad =
            switch (secretStorage, ownListLoaded) {
            case (.loaded, true): .loaded
            case (.notLoaded, _), (.loaded, false): .loading
            }
        return AccountCryptoConfiguration(
            load: load, secretStorage: try SecretStorageReading.contents(in: source), published: published, held: held,
            unpublished: try IdentityJournal.unpublishedIdentity(in: source), backup: backup,
            preference: try SecretStorageReading.backupPreference(in: source))
    }
}

/// Whether a configuration's inputs are loaded.
package enum ConfigurationLoad: Sendable, Equatable {
    /// Own keys or secret-storage data not loaded yet.
    case loading
    /// Both loaded.
    case loaded
}

/// The server's backup as the configuration sees it.
package enum BackupConfiguration: Sendable, Equatable {
    /// Not read yet.
    case notRead
    /// The server has no backup.
    case absent
    /// The server's current version, whose `auth_data` Fabric cannot read: nothing can be trusted about it.
    case unusable(BackupVersionID)
    /// The current version and how far Fabric may trust it.
    case version(HeldBackupVersion, BackupVersionStanding)
}
