internal import FabricCore
package import FabricCrypto
internal import FabricProtocol
package import FabricStore
internal import os

/// The backup private key this device holds (EI 1.25, 1.27): the key that opens the current version, and the
/// adoption of a key obtained from a trusted source.
///
/// A key is adopted only when it derives the current version's `public_key` (the "enter the recovery key (key
/// match)" repair of EI 1.26, and the path by which an identity operation hands over the key it read from
/// secret storage); the adoption re-evaluates the version's trust in the same transaction, after which the
/// restore job starts by itself and uploads resume. A key that opens no current version is refused and
/// nothing is stored, so a stale key never replaces a working one.
///
/// ```swift
/// switch try BackupKeys.adopt(try BackupPrivateKey(representation: typed), source: .userEntry, own: own, in: &txn) {
/// case .adopted(let trust): ...
/// case .noKnownVersion, .doesNotOpenVersion: ...
/// }
/// ```
package enum BackupKeys {
    /// The held key that opens `version`, if this device holds it.
    package static func openingKey<Source: CryptoStateSource & ~Copyable>(for version: KnownBackupVersion, in source: borrowing Source)
        throws(StoreFailure) -> BackupPrivateKey?
    {
        guard case .found(let held) = try PrivateKeyStore.key(.backupDecryption, in: source),
            let published = try? Curve25519PublicKey(base64: version.authData.publicKey), held.publicKey == published.bytes,
            let key = try? BackupPrivateKey(secret: held.material.secret)
        else {
            return nil
        }
        return key
    }

    /// Stores `key`, obtained from `source`, when it opens the current version, and records the trust that
    /// results.
    package static func adopt(_ key: BackupPrivateKey, source: KeySource, own: OwnDevice, in txn: inout WriteTransaction)
        throws(StoreFailure) -> BackupKeyAdoption
    {
        let state = try BackupStateStore.current(in: txn)
        guard let version = state.known else {
            return .noKnownVersion
        }
        guard let published = try? Curve25519PublicKey(base64: version.authData.publicKey), published == key.publicKey,
            let material = try? PrivateKeyMaterial(key.key.secret)
        else {
            Log.backup.notice("an entered backup key does not open the current version; nothing stored")
            return .doesNotOpenVersion
        }
        try PrivateKeyStore.store(material, as: .backupDecryption, publicKey: published.bytes, source: source, in: &txn)
        let trust = try BackupTrustEvaluation.evaluate(version, own: own, in: txn)
        if state.trust != .notApplicable {
            try BackupStateStore.setTrust(trust.code, in: &txn)
        }
        Log.backup.info("backup key adopted; trust \(String(describing: trust.code), privacy: .public)")
        return .adopted(trust)
    }
}

/// What adopting a backup key did.
package enum BackupKeyAdoption: Sendable, Equatable {
    /// Stored; the version now has this trust.
    case adopted(BackupTrust)
    /// No version is known (never read, or the server has none): nothing stored.
    case noKnownVersion
    /// The key does not derive the current version's public key: nothing stored.
    case doesNotOpenVersion
}
