internal import CryptoKit
package import FabricSQLite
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
    /// Agent access's grant-anchor key (agent access 4.3, CR-W12-51): the MAC of an account's grant set in the Keychain
    /// item `agent-access.grant-anchor`.
    case agentAccessGrantAnchor
    /// Agent access's control key (agent access 4.7, 11): the MACs of step answers and of control requests.
    case agentAccessControl
    /// Agent access's request key (agent access 4.3): the MACs of `access_request` rows.
    case agentAccessRequest
    /// Agent access's activity key (agent access 11): the keyed digest of the conversation in a counted activity row's
    /// aggregation key, so the unsealed column never names whom the user talks to.
    case agentAccessActivity
    /// Agent access's server keys (agent access 4.8, CR-W12-109): the agent's composition reads one 32-byte code under
    /// this key per account store and derives the token, command and step keys from it, so the sealing key's bytes
    /// never leave FabricStore.
    case agentAccessServer
    /// The key of one search file's sealed pages (DC 2.8.3): its key generation and the salt drawn when the file was
    /// created, so every file has a key of its own. `PageKey(_:)` takes it to the sealed-page layer.
    case searchPages(generation: UInt32, salt: SearchFileSalt)

    /// The HKDF `info`: the label, and for the search file's pages the generation as 4 big-endian bytes and the salt.
    var info: [UInt8] {
        switch self {
        case .searchPages(let generation, let salt):
            Array(label.utf8) + [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: generation >> $0) } + salt.bytes
        case .searchIndex, .agentAccessGrantAnchor, .agentAccessControl, .agentAccessRequest, .agentAccessActivity,
            .agentAccessServer:
            Array(label.utf8)
        }
    }

    /// The HKDF `info` label; versioned, so a later derivation can coexist with this one. Agent access's labels are
    /// the ones AA 4.8 names, so both roles derive the same keys.
    var label: String {
        switch self {
        case .searchIndex: "fabric.derived-key.search-index.v1"
        case .agentAccessGrantAnchor: "fabric.agentAccess.grantAnchor.v1"
        case .agentAccessControl: "fabric.agentAccess.control.v1"
        case .agentAccessRequest: "fabric.agentAccess.request.v1"
        case .agentAccessActivity: "fabric.agentAccess.activity.v1"
        case .agentAccessServer: "fabric.agentAccess.server.v1"
        case .searchPages: "fabric.derived-key.search-pages.v1"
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
    fileprivate let key: SymmetricKey
    /// What it was derived for.
    fileprivate let purpose: DerivedKeyPurpose

    /// Wraps a key derived for `purpose`.
    init(key: SymmetricKey, purpose: DerivedKeyPurpose) {
        self.key = key
        self.purpose = purpose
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

    /// The whole 32-byte `HMAC-SHA256(key, message)`, for a MAC another process checks (agent access 4.3, 11).
    package func authenticationCode(for message: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
    }

    /// Whether `code` is the whole `HMAC-SHA256(key, message)`, compared in constant time, so a MAC read from a file
    /// another process may have written reveals nothing about the right one by its timing.
    package func authenticates(_ code: [UInt8], for message: [UInt8]) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(code, authenticating: message, using: key)
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

extension SealingKeyProvider {
    /// The key derived from the current sealing key for `purpose`; `sealingKeyUnavailable` while the provider
    /// has no key, like every seal and unseal (C29).
    package func derivedKey(_ purpose: DerivedKeyPurpose) throws(StoreFailure) -> DerivedKey {
        DerivedKey(key: try SealingCodec.derive(purpose, with: self), purpose: purpose)
    }

    /// Seals `plaintext` for one row of one column of a database that is not this account's store (agent access 4.3,
    /// 11: a grant body in `registry.sqlite`, an activity detail in `agent.sqlite`), with the codec and associated data
    /// every sealed column uses. BB 10.5 change (W12.7d, CR-W12-51): those databases hold rows of several accounts, so
    /// no transaction carries one account's key.
    package func seal(_ plaintext: [UInt8], column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> SealedBlob {
        try SealingCodec.seal(plaintext, column: column, rowKey: rowKey, with: self)
    }

    /// Opens a blob `seal(_:column:rowKey:)` sealed for this row of this column; any mismatch is `corruptRow`.
    package func unseal(_ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> [UInt8] {
        try SealingCodec.unseal(blob, column: column, rowKey: rowKey, with: self)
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

/// The 16 random bytes drawn each time a search file is created (DC 2.8.3, finding 8), kept beside the key generation
/// in the account store's `search_state`: no two files ever share a key.
package struct SearchFileSalt: Sendable, Hashable, CustomReflectable {
    /// The bytes.
    package let bytes: [UInt8]

    /// A fresh salt from the system's generator.
    package static func random() -> SearchFileSalt {
        var generator = SystemRandomNumberGenerator()
        return SearchFileSalt(checked: (0 ..< 16).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// A stored salt; nil unless it has 16 bytes.
    package init?(bytes: [UInt8]) {
        guard bytes.count == 16 else {
            return nil
        }
        self.bytes = bytes
    }

    /// Sixteen bytes already checked.
    private init(checked bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// An empty mirror: a salt is not secret, but it names a file and is not logged either.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The page key of the search file made from a key the store derived (DC 2.8.3).
extension PageKey {
    /// The page key of the search file (DC 2.8.3) from `derivedKey(.searchPages(generation:))`; nil for a key derived
    /// for any other purpose, so no other key can seal the file's pages.
    package init?(_ key: DerivedKey) {
        guard case .searchPages(let generation, _) = key.purpose else {
            return nil
        }
        self.init(key: key.key, generation: generation)
    }
}
