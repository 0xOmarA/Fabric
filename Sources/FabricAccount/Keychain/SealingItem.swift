package import FabricCore
package import FabricStore

/// The value of an account's sealing-key item: `version (1) ‖ store_id (16) ‖ sealing key (32) ‖ watermark (8,
/// big-endian)` (EI 1.6).
///
/// The item names the store it protects, so a value another process wrote over it (K5: any application of the
/// user may overwrite an item's value without a dialog) or a value copied from another store is recognised and
/// never used; the watermark is the Keychain mirror of `identity_binding.watermark` (EI 1.7). The whole value is
/// a secret, so it travels as `SecretBytes`, and this file is on the reveal allowlist (lint L5).
///
/// ```swift
/// switch SealingItem.decode(value) {
/// case .decoded(let item): compare(item.storeID, item.watermark)
/// case .malformed(let defect): reportMismatch(defect)
/// }
/// ```
package struct SealingItem: Sendable, CustomReflectable {
    /// The store the key protects.
    package let storeID: StoreID
    /// The key, ready for the sealing codec.
    package let sealingKey: SealingKey
    /// The key's raw bytes, kept to recompute the store's key check and to re-encode the item.
    let keyMaterial: SecretBytes
    /// The highest custody watermark mirrored so far.
    package let watermark: CustodyWatermark

    /// An item for `storeID` holding `keyMaterial` at `watermark`; the material must be 32 bytes.
    init(storeID: StoreID, keyMaterial: SecretBytes, watermark: CustodyWatermark) throws(SealingKeyError) {
        self.storeID = storeID
        self.keyMaterial = keyMaterial
        sealingKey = try SealingKey(keyMaterial)
        self.watermark = watermark
    }

    /// The layout version this build writes and reads.
    static let version: UInt8 = 1
    /// The encoded length: version, store ID, key, watermark.
    static let encodedLength = 1 + 16 + 32 + 8

    /// The same item with a new watermark (the mirror's rewrite keeps store ID and key).
    func mirroring(_ watermark: CustodyWatermark) -> SealingItem {
        SealingItem(storeID: storeID, sealingKey: sealingKey, keyMaterial: keyMaterial, watermark: watermark)
    }

    /// The item's bytes.
    func encoded() -> SecretBytes {
        let key = keyMaterial.withSecretBytes { $0 }
        let counter = (0..<8).reversed().map { UInt8(truncatingIfNeeded: watermark.value >> (UInt64($0) * 8)) }
        return SecretBytes([Self.version] + storeID.bytes + key + counter)
    }

    /// Decodes an item's bytes; any other layout is malformed, never a key.
    static func decode(_ value: SecretBytes) -> SealingItemDecoding {
        value.withSecretBytes { bytes -> SealingItemDecoding in
            guard let version = bytes.first else {
                return .malformed(.wrongLength(0))
            }
            let rest = bytes.dropFirst()
            guard version == Self.version else {
                return .malformed(.unknownVersion(version))
            }
            guard bytes.count == encodedLength else {
                return .malformed(.wrongLength(bytes.count))
            }
            let storeBytes = Array(rest.prefix(16))
            let key = Array(rest.dropFirst(16).prefix(32))
            let counter = rest.suffix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            do {
                let item = try SealingItem(
                    storeID: try StoreID(bytes: storeBytes), keyMaterial: SecretBytes(key),
                    watermark: CustodyWatermark(counter))
                return .decoded(item)
            } catch {
                return .malformed(.wrongLength(bytes.count))
            }
        }
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }

    /// An item from parts already validated.
    private init(storeID: StoreID, sealingKey: SealingKey, keyMaterial: SecretBytes, watermark: CustodyWatermark) {
        self.storeID = storeID
        self.sealingKey = sealingKey
        self.keyMaterial = keyMaterial
        self.watermark = watermark
    }
}

/// The result of decoding an item's bytes.
package enum SealingItemDecoding: Sendable {
    /// A well-formed item.
    case decoded(SealingItem)
    /// Bytes that are not an item of this layout.
    case malformed(MalformedItem)
}

/// Why an item's bytes are not a sealing item.
package enum MalformedItem: Sendable, Hashable {
    /// The first byte names a layout this build does not know.
    case unknownVersion(UInt8)
    /// The value has this many bytes instead of the layout's length.
    case wrongLength(Int)
}
