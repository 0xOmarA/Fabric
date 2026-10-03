internal import FabricCore
internal import FabricCrypto
internal import FabricStore

/// `identity_binding.key_check`: HMAC-SHA-256(sealing key, "fabric.sealing.check" ‖ store_id) (EI 1.5, 1.6).
///
/// The store keeps it so that a wrong key is recognised before any sealed row is tried, which keeps C6's
/// bad-MAC boot loops from starting; together with the store ID embedded in the Keychain item it detects a
/// value another process wrote over the item (K5). The tag reveals nothing about the key.
///
/// ```swift
/// guard KeyCheck.of(item).matches(binding.keyCheck) else { return .keyMissing(.mismatched(.keyCheckFailed)) }
/// ```
package struct KeyCheck: Sendable, Hashable {
    /// The 32 tag bytes.
    package let bytes: [UInt8]

    /// Validates a stored tag.
    package init(bytes: [UInt8]) throws(KeyCheckError) {
        guard bytes.count == 32 else {
            throw .wrongLength(bytes.count)
        }
        self.bytes = bytes
    }

    /// The check of `keyMaterial` for `storeID`.
    static func compute(keyMaterial: SecretBytes, storeID: StoreID) -> KeyCheck {
        KeyCheck(validated: HMACSHA256.tag(key: keyMaterial, message: label + storeID.bytes))
    }

    /// The check of the key an item holds, for the store the item names.
    static func of(_ item: SealingItem) -> KeyCheck {
        compute(keyMaterial: item.keyMaterial, storeID: item.storeID)
    }

    /// Whether `stored` equals this check, compared in constant time.
    func matches(_ stored: KeyCheck) -> Bool {
        switch ConstantTime.equal(bytes, stored.bytes) {
        case .equal: true
        case .different: false
        }
    }

    /// The domain label of the check.
    private static let label = Array("fabric.sealing.check".utf8)

    /// Wraps a tag known to be 32 bytes.
    private init(validated bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// Why stored bytes are not a key check.
package enum KeyCheckError: Error, Sendable, Equatable {
    /// A key check has 32 bytes; this many were stored.
    case wrongLength(Int)
}
