internal import CryptoKit
internal import Foundation

/// What a key derived from the store's sealing key is for (DC 14.3).
///
/// BB 10.5 change (W6.3): DC 14.3 names `SealingKeyProvider.derivedKey(.searchIndex)`, which the frozen
/// FabricStore API did not have. The smallest correct addition is this purpose enum, `DerivedKey`, and
/// `derivedKey(_:)` on the provider and on both transaction kinds; the HKDF itself lives in `SealingCodec`, the
/// one file that touches the sealing key's bytes. A purpose is a closed case, never a free label, so two
/// callers cannot derive the same key by accident.
package enum DerivedKeyPurpose: Sendable, Hashable {
    /// The blind-token key of the search index: `HMAC-SHA256(searchKey, kindTag ‖ token)` (DC 14.3).
    case searchIndex

    /// The HKDF `info` label; versioned, so a later derivation can coexist with this one.
    var label: String {
        switch self {
        case .searchIndex: "fabric.derived-key.search-index.v1"
        }
    }
}

/// A 256-bit key derived from the sealing key for one purpose. Unloggable: an empty mirror and no printable
/// conformance; its bytes never leave CryptoKit.
///
/// It only authenticates: callers get truncated HMAC-SHA256 codes, which is all the search index needs, so no
/// target above FabricStore imports CryptoKit for it (BB 1.1 frameworks).
///
/// ```swift
/// let key = try txn.derivedKey(.searchIndex)
/// let codes = key.truncatedCodes(for: [[1] + Array("hello".utf8)], length: 6)
/// ```
package struct DerivedKey: Sendable, CustomReflectable {
    /// The derived key.
    private let key: SymmetricKey

    /// Wraps a derived key.
    init(key: SymmetricKey) {
        self.key = key
    }

    /// The first `length` bytes of `HMAC-SHA256(key, message)` for each message, in order.
    ///
    /// The keyed state is set up once and copied per message, so a document's hundreds of tokens pay the key
    /// schedule once (DC D17's 1.4 µs per token is the uncopied cost).
    package func truncatedCodes(for messages: [[UInt8]], length: Int) -> [[UInt8]] {
        let keyed = HMAC<SHA256>(key: key)
        return messages.map { message in
            var hmac = keyed
            hmac.update(data: message)
            return Array(hmac.finalize().prefix(length))
        }
    }

    /// The first `length` bytes of `HMAC-SHA256(key, message)`.
    package func truncatedCode(for message: [UInt8], length: Int) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: message, using: key).prefix(length))
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

extension SealingKeyProvider {
    /// The key derived from the current sealing key for `purpose`; `sealingKeyUnavailable` while the provider
    /// has no key, like every seal and unseal (C29).
    package func derivedKey(_ purpose: DerivedKeyPurpose) throws(StoreFailure) -> DerivedKey {
        DerivedKey(key: try SealingCodec.derive(purpose, with: self))
    }
}

extension WriteTransaction {
    /// The key derived from the store's sealing key for `purpose` (projections that index inline).
    package func derivedKey(_ purpose: DerivedKeyPurpose) throws(StoreFailure) -> DerivedKey {
        try sealing.derivedKey(purpose)
    }
}

extension ReadTransaction {
    /// The key derived from the store's sealing key for `purpose` (queries and job chunks on a reader).
    package func derivedKey(_ purpose: DerivedKeyPurpose) throws(StoreFailure) -> DerivedKey {
        try sealing.derivedKey(purpose)
    }
}
