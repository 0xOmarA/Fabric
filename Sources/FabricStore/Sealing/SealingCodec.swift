internal import CryptoKit
package import FabricCore
internal import Foundation

/// AES-GCM sealing of stored values under the store's sealing key (DC 2.4).
///
/// The associated data is `module | table | column | row key`, so a sealed value authenticates only in the
/// row and column it was written for: copied into another row it fails with `corruptRow`, never decrypting
/// to plausible data. The blob is `version (1) ‖ nonce (12) ‖ ciphertext ‖ tag (16)`; the version byte lets
/// a later codec coexist with rows written by this one. This file is on `scripts/reveal-allowlist.txt`
/// because it is the one place the sealing key's bytes are used (backbone 7.3).
enum SealingCodec {
    /// The format version this build writes and reads.
    static let formatVersion: UInt8 = 1

    /// The smallest valid blob: version, nonce and tag around an empty ciphertext.
    static let minimumLength = 1 + 12 + 16

    /// Seals `plaintext` for one row of one column.
    static func seal(
        _ plaintext: [UInt8], column: SealedColumn, rowKey: [UInt8], with provider: any SealingKeyProvider
    ) throws(StoreFailure) -> SealedBlob {
        let key = try usableKey(provider)
        let associated = column.associatedData(rowKey: rowKey)
        let combined: Data? = key.secret.withSecretBytes { bytes in
            try? AES.GCM.seal(plaintext, using: SymmetricKey(data: bytes), authenticating: associated).combined
        }
        guard let combined else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "AES-GCM refused to seal \(column)"))
        }
        return SealedBlob(bytes: [formatVersion] + Array(combined))
    }

    /// Opens a blob sealed for this row of this column; any mismatch is `corruptRow`, never absence (C29).
    static func unseal(
        _ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8], with provider: any SealingKeyProvider
    ) throws(StoreFailure) -> [UInt8] {
        let key = try usableKey(provider)
        guard blob.bytes.count >= minimumLength, blob.bytes.first == formatVersion else {
            throw .corruptRow(column.location(.sealedFormat))
        }
        let associated = column.associatedData(rowKey: rowKey)
        let opened: Data? = key.secret.withSecretBytes { bytes in
            guard let box = try? AES.GCM.SealedBox(combined: blob.bytes.dropFirst()) else {
                return nil
            }
            return try? AES.GCM.open(box, using: SymmetricKey(data: bytes), authenticating: associated)
        }
        guard let opened else {
            throw .corruptRow(column.location(.sealedAuthenticationFailed))
        }
        return Array(opened)
    }

    /// A key derived from the sealing key for one purpose with HKDF-SHA256 (no salt, the purpose's `info`: its label,
    /// and for the search file's pages the key generation), so the purpose key changes exactly when the sealing key does and reveals nothing about it
    /// (DC 14.3 `derivedKey(.searchIndex)`, BB 10.5 change recorded with `DerivedKeyPurpose`).
    static func derive(_ purpose: DerivedKeyPurpose, with provider: any SealingKeyProvider) throws(StoreFailure)
        -> SymmetricKey
    {
        let key = try usableKey(provider)
        return key.secret.withSecretBytes { bytes in
            HKDF<SHA256>.deriveKey(
                inputKeyMaterial: SymmetricKey(data: bytes), info: purpose.info, outputByteCount: 32)
        }
    }

    /// The key, or the typed wait when the provider has none (backbone 5.2).
    private static func usableKey(_ provider: any SealingKeyProvider) throws(StoreFailure) -> SealingKey {
        switch provider.currentSealingKey() {
        case .available(let key): key
        case .unavailable(let reason): throw .sealingKeyUnavailable(reason)
        }
    }
}

/// One sealed column of one table, the first half of a sealed value's associated data.
package struct SealedColumn: Sendable, Hashable, PublicLogValue {
    /// The module owning the table.
    package let module: SchemaModuleID
    /// The table.
    package let table: String
    /// The column.
    package let column: String

    /// A sealed column.
    package init(module: SchemaModuleID, table: String, column: String) {
        self.module = module
        self.table = table
        self.column = column
    }

    /// `module.table.column`; schema names are Fabric constants and log `.public`.
    package var description: String { "\(module).\(table).\(column)" }

    /// `module | table | column | rowKey`.
    func associatedData(rowKey: [UInt8]) -> [UInt8] {
        let separator = UInt8(ascii: "|")
        return Array(module.rawValue.utf8) + [separator] + Array(table.utf8) + [separator] + Array(column.utf8)
            + [separator] + rowKey
    }

    /// The `corruptRow` location of a defect in this column.
    func location(_ defect: RowDefect) -> RowLocation {
        RowLocation(module: module, column: "\(table).\(column)", defect: defect)
    }
}

/// Sealed bytes as stored (backbone 7.3): ciphertext, unloggable by construction like every wrapper.
package struct SealedBlob: Sendable, Equatable, CustomReflectable, SQLBindable {
    /// The stored bytes: version, nonce, ciphertext and tag.
    package let bytes: [UInt8]

    /// Wraps stored bytes.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// Binds the bytes as a blob.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(bytes)
    }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

extension RowCursor {
    /// The sealed blob at `index`.
    package func sealed(_ index: Int32) throws(StoreFailure) -> SealedBlob {
        SealedBlob(bytes: try blob(index))
    }
}
