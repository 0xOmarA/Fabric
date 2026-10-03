package import FabricStore

/// The repository of `private_key` (EI 1.5, 1.23, 1.25, 1.27): the cross-signing and backup private keys
/// this device holds, sealed, with the public key derived from each and where it came from.
///
/// Holding or losing a private key changes the own identity state and the configuration verdict, both
/// computed from `trust` at `.account`, so every write marks it. Storing a key produces no outbound output
/// and never advances the custody watermark.
///
/// ```swift
/// try PrivateKeyStore.store(material, as: .selfSigning, publicKey: derived, source: .secretStorage, in: &txn)
/// if case .found(let key) = try PrivateKeyStore.key(.backupDecryption, in: snapshot) { ... }
/// ```
package enum PrivateKeyStore {
    /// The key held for `usage`.
    package static func key<Source: CryptoStateSource & ~Copyable>(
        _ usage: PrivateKeyUsage, in source: borrowing Source
    ) throws(StoreFailure) -> PrivateKeyLookup {
        guard let row = try source.query(PrivateKeyQuery.read, usage).first else {
            return .confirmedAbsent
        }
        let material = try CryptoStateCodec.open(
            row.secret, as: PrivateKeyMaterial.self, at: secretLocation(of: usage), in: source)
        return .found(StoredPrivateKey(usage: usage, material: material, publicKey: row.publicKey, source: row.source))
    }

    /// Stores (or replaces) the key held for `usage`.
    package static func store(
        _ material: PrivateKeyMaterial, as usage: PrivateKeyUsage, publicKey: [UInt8], source: KeySource,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let sealed = try CryptoStateCodec.seal(material, at: secretLocation(of: usage), in: txn)
        try txn.execute(
            PrivateKeyUpsert.upsert, Parameters(usage, sealed, publicKey, source), effect: .changes([.trust: [.account]]))
    }

    /// Forgets the key held for `usage` (an identity reset or a key that no longer matches the published one).
    package static func remove(_ usage: PrivateKeyUsage, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(PrivateKeyDelete.delete, usage, effect: .changes([.trust: [.account]]))
    }

    /// Where the sealed key for `usage` lives.
    package static func secretLocation(of usage: PrivateKeyUsage) -> SealedLocation {
        SealedLocation(table: "private_key", column: "secret", rowKey: RowKey.integer(usage.rawValue))
    }
}

/// What a transaction knows about one private key.
package enum PrivateKeyLookup: Sendable {
    /// The device holds the key.
    case found(StoredPrivateKey)
    /// The device does not hold it.
    case confirmedAbsent
}

/// A private key as stored. Unloggable: it holds the key material.
package struct StoredPrivateKey: Sendable, CustomReflectable {
    /// Which key it is.
    package let usage: PrivateKeyUsage
    /// The 32 secret bytes.
    package let material: PrivateKeyMaterial
    /// The public key derived from it when stored, compared with the published one.
    package let publicKey: [UInt8]
    /// How this device obtained it.
    package let source: KeySource

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// One `private_key` row with the secret still sealed.
private struct PrivateKeyRow: SQLRowDecodable, Sendable {
    /// `secret`.
    let secret: SealedBlob
    /// `public_key`.
    let publicKey: [UInt8]
    /// `source`.
    let source: KeySource

    /// Decodes `secret, public_key, source`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        secret = try row.sealed(0)
        publicKey = try row.blob(1)
        source = try row.code(KeySource.self, 2)
    }
}

/// Reads one key.
private enum PrivateKeyQuery: StoreQuery {
    /// The read.
    case read

    /// The usage.
    typealias Bindings = PrivateKeyUsage
    /// The row.
    typealias Row = PrivateKeyRow

    /// The SQL.
    var sql: StaticString { "SELECT secret, public_key, source FROM private_key WHERE usage = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Stores or replaces one key.
private enum PrivateKeyUpsert: StoreStatement {
    /// The upsert.
    case upsert

    /// Usage, sealed secret, public key and source.
    typealias Bindings = Parameters<PrivateKeyUsage, SealedBlob, [UInt8], KeySource>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO private_key (usage, secret, public_key, source) VALUES (?, ?, ?, ?)
        ON CONFLICT (usage) DO UPDATE SET secret = excluded.secret, public_key = excluded.public_key, source = excluded.source
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes one key.
private enum PrivateKeyDelete: StoreStatement {
    /// The delete.
    case delete

    /// The usage.
    typealias Bindings = PrivateKeyUsage

    /// The SQL.
    var sql: StaticString { "DELETE FROM private_key WHERE usage = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
