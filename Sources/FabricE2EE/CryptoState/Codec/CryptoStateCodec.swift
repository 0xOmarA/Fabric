internal import FabricCore
internal import FabricStore
internal import os

/// Fabric's own per-row versioned encoding of crypto state inside sealed columns (EI 1.3, 1.5, C7).
///
/// The plaintext of every sealed crypto column is `codec version (1) ‖ payload`, where the payload is the
/// state's own layout (FabricCrypto's format-tagged encodings, or raw key bytes). The version is per row, so
/// rows written by different builds coexist and each decodes by its own version. A version this build does
/// not know, or a payload that does not decode, is `corruptRow(.sealedFormat)` for that row alone: it is
/// never read as a default and never as absent, and neighbouring rows still decode (EI 2.3, multi-process
/// 12). There is no foreign pickle format and no heuristic upgrade, so the libolm-pickle class of migration
/// bug cannot occur (element-web#27447).
///
/// This file is on `scripts/reveal-allowlist.txt`: sealing needs the payload's bytes for AES-GCM.
///
/// ```swift
/// let blob = try CryptoStateCodec.seal(successor, at: OlmSessionStore.stateLocation(of: id), in: txn)
/// let state = try CryptoStateCodec.open(blob, as: OlmSessionState.self, at: location, in: snapshot)
/// ```
package enum CryptoStateCodec {
    /// The codec version this build writes.
    package static let currentVersion: UInt8 = 1

    /// Seals `value` for one row of one column, prefixed with the current codec version.
    static func seal<Value: CryptoStateValue>(
        _ value: Value, at location: SealedLocation, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> SealedBlob {
        var plaintext = value.cryptoState.withSecretBytes { [currentVersion] + $0 }
        defer { plaintext.replaceSubrange(plaintext.indices, with: repeatElement(0, count: plaintext.count)) }
        return try txn.seal(plaintext, column: location.column, rowKey: location.rowKey)
    }

    /// Opens a blob sealed for this row of this column and decodes it by its own codec version.
    static func open<Value: CryptoStateValue, Source: CryptoStateSource & ~Copyable>(
        _ blob: SealedBlob, as type: Value.Type, at location: SealedLocation, in source: borrowing Source
    ) throws(StoreFailure) -> Value {
        var plaintext = try source.unseal(blob, column: location.column, rowKey: location.rowKey)
        defer { plaintext.replaceSubrange(plaintext.indices, with: repeatElement(0, count: plaintext.count)) }
        switch plaintext.first {
        case .some(currentVersion):
            do {
                return try Value(cryptoState: SecretBytes(Array(plaintext.dropFirst())))
            } catch {
                Log.crypto.fault(
                    "sealed crypto state in \(location.column.description, privacy: .public) does not decode: \(String(describing: error), privacy: .public)"
                )
                throw location.corrupt()
            }
        case .some(let unknown):
            Log.crypto.fault(
                "sealed crypto state in \(location.column.description, privacy: .public) has unknown codec version \(unknown, privacy: .public)"
            )
            throw location.corrupt()
        case .none:
            throw location.corrupt()
        }
    }
}
