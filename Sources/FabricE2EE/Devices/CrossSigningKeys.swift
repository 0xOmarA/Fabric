package import FabricCore
package import FabricCrypto
package import FabricProtocol
package import FabricStore
internal import FabricJSON
internal import os

/// The cross-signing keys a `/keys/query` response lists for a user, checked and stored for the trust graph
/// (EI 1.14, 1.23).
///
/// The master key must name the user and carry the `master` usage and exactly one Ed25519 key named by its own
/// public key; the self-signing and user-signing keys must also be signed by that master key. A key whose check
/// fails is stored as `invalid`, which the trust graph reads as no identity with a warning; it is never dropped
/// silently, so a server serving a bad key is visible.
///
/// ```swift
/// try CrossSigningKeys.store(listed, of: bob, nid: bobNid, in: &txn)
/// ```
package enum CrossSigningKeys {
    /// Validates and stores the keys listed for `owner`; a role the response no longer lists is removed.
    package static func store(
        _ listed: ListedCrossSigningKeys, of owner: UserId, nid: UserNid, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let master = listed.master.map { validated($0, role: .master, owner: owner, signer: nil) }
        let masterKey: Ed25519PublicKey? =
            switch master {
            case .some(.valid(let key, _)): key
            case .some(.invalid), .some(.unusable), .none: nil
            }
        let checked: [CrossSigningRole: CheckedCrossSigningKey] = [
            .master: master,
            .selfSigning: listed.selfSigning.map { validated($0, role: .selfSigning, owner: owner, signer: masterKey) },
            .userSigning: listed.userSigning.map { validated($0, role: .userSigning, owner: owner, signer: masterKey) },
        ].compactMapValues { $0 }
        for role in CrossSigningRole.allCases {
            switch checked[role] {
            case .some(.valid(let key, let bytes)):
                try txn.execute(
                    CrossSigningWrite.upsert, Parameters(nid, role, key.bytes, bytes, KeyValidity.valid),
                    effect: .changes([.trust: [.user(owner)]]))
            case .some(.invalid(let key, let bytes)):
                Log.crypto.notice("cross-signing key refused for a user; stored as invalid")
                try txn.execute(
                    CrossSigningWrite.upsert, Parameters(nid, role, key.bytes, bytes, KeyValidity.invalid),
                    effect: .changes([.trust: [.user(owner)]]))
            case .some(.unusable):
                Log.crypto.notice("cross-signing key without one decodable Ed25519 key ignored")
                try txn.execute(CrossSigningDelete.role, Parameters(nid, role), effect: .changes([.trust: [.user(owner)]]))
            case .none:
                try txn.execute(CrossSigningDelete.role, Parameters(nid, role), effect: .changes([.trust: [.user(owner)]]))
            }
        }
    }

    /// Adds the signatures of `signed`, `owner`'s master key object as a held pin's confirmed upload carried it (EI 1.12),
    /// to the stored object, so the item's condition sees our signature before the next `/keys/query` of the user stores
    /// the server's copy; the stored object's other signatures stay. Nothing is written when the stored master key is
    /// another one or not valid. Marks `trust` at the user.
    static func adoptSigned(master signed: [UInt8], of owner: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(owner), case .found(let stored) = try key(.master, of: nid, in: txn),
            stored.validity == .valid, case .object(var merged)? = try? JSONDocument.parse(stored.signedJSON).root.value(),
            case .object(let uploaded)? = try? JSONDocument.parse(signed).root.value(), case .object(let added)? = uploaded["signatures"]
        else {
            return
        }
        var signatures: JSONObject
        if case .object(let held)? = merged["signatures"] {
            signatures = held
        } else {
            signatures = JSONObject()
        }
        for member in added.members {
            guard case .object(let mine) = member.value else {
                continue
            }
            var bySigner: JSONObject
            if case .object(let present)? = signatures[member.key] {
                bySigner = present
            } else {
                bySigner = JSONObject()
            }
            for signature in mine.members {
                bySigner[signature.key] = signature.value
            }
            signatures[member.key] = .object(bySigner)
        }
        merged["signatures"] = .object(signatures)
        let bytes = JSONValue.object(merged).encoded()
        guard let object = try? CrossSigningKeyObject(json: try JSONDocument.parse(bytes).root),
            case .valid(let key, _) = validated(object, role: .master, owner: owner, signer: nil), key.bytes == stored.publicKey
        else {
            return
        }
        try txn.execute(
            CrossSigningWrite.upsert, Parameters(nid, CrossSigningRole.master, stored.publicKey, bytes, KeyValidity.valid),
            effect: .changes([.trust: [.user(owner)]]))
    }

    /// The stored key of `role` for `user`.
    package static func key<Source: CryptoStateSource & ~Copyable>(
        _ role: CrossSigningRole, of user: UserNid, in source: borrowing Source
    ) throws(StoreFailure) -> CrossSigningKeyLookup {
        guard let row = try source.query(CrossSigningQuery.one, Parameters(user, role)).first else {
            return .confirmedAbsent
        }
        return .found(row.key)
    }

    /// Checks one key object for `role`; `signer` is the user's valid master key, required for the other roles.
    private static func validated(
        _ object: CrossSigningKeyObject, role: CrossSigningRole, owner: UserId, signer: Ed25519PublicKey?
    ) -> CheckedCrossSigningKey {
        let bytes = object.received?.bytes ?? object.jsonValue().encoded()
        let entries = object.keys.entries.filter { $0.id.algorithm == .ed25519 }
        guard entries.count == 1, let entry = entries.first, entry.id.identifier == entry.value,
            let key = try? Ed25519PublicKey(base64: entry.value)
        else {
            return .unusable
        }
        guard object.userId == owner, object.usage.contains(role.usage) else {
            return .invalid(key, bytes)
        }
        switch role {
        case .master:
            return .valid(key, bytes)
        case .selfSigning, .userSigning:
            guard let signer,
                let text = object.signatures?.signature(by: owner, key: KeyID(algorithm: .ed25519, identifier: signer.base64)),
                let signature = try? Ed25519Signature(base64: text), let covered = try? object.signedBytes(),
                case .valid = signer.verifies(signature, over: covered)
            else {
                return .invalid(key, bytes)
            }
            return .valid(key, bytes)
        }
    }
}

/// The cross-signing keys one response lists for one user.
package struct ListedCrossSigningKeys: Sendable, Equatable {
    /// `master_keys[user]`.
    package let master: CrossSigningKeyObject?
    /// `self_signing_keys[user]`.
    package let selfSigning: CrossSigningKeyObject?
    /// `user_signing_keys[user]` (only ever listed for the account's own user).
    package let userSigning: CrossSigningKeyObject?

    /// Listed keys from their parts.
    package init(master: CrossSigningKeyObject?, selfSigning: CrossSigningKeyObject?, userSigning: CrossSigningKeyObject?) {
        self.master = master
        self.selfSigning = selfSigning
        self.userSigning = userSigning
    }
}

/// What a transaction knows about one cross-signing key.
package enum CrossSigningKeyLookup: Sendable, Equatable {
    /// The store holds a key for the role.
    case found(StoredCrossSigningKey)
    /// No key is stored for the role.
    case confirmedAbsent
}

/// A cross-signing key as stored.
package struct StoredCrossSigningKey: Sendable, Equatable {
    /// The 32 public key bytes.
    package let publicKey: [UInt8]
    /// The key object exactly as received.
    package let signedJSON: [UInt8]
    /// Whether its required signature checked out.
    package let validity: KeyValidity
}

/// The wire usage of a role.
extension CrossSigningRole {
    /// The `usage` value the key must carry.
    var usage: CrossSigningUsage {
        switch self {
        case .master: .master
        case .selfSigning: .selfSigning
        case .userSigning: .userSigning
        }
    }
}

/// A checked key with the bytes it is stored with.
private enum CheckedCrossSigningKey: Sendable {
    /// Valid: its public key and object bytes.
    case valid(Ed25519PublicKey, [UInt8])
    /// Invalid (wrong user or usage, or a missing or bad master signature): its key and object bytes.
    case invalid(Ed25519PublicKey, [UInt8])
    /// Not exactly one decodable Ed25519 key named by itself: nothing to store.
    case unusable
}

/// One `cross_signing_key` row's stored columns.
private struct CrossSigningRow: SQLRowDecodable, Sendable {
    /// The decoded key.
    let key: StoredCrossSigningKey

    /// Decodes `public_key, signed_json, validity`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = StoredCrossSigningKey(
            publicKey: try row.blob(0), signedJSON: try row.blob(1), validity: try row.code(KeyValidity.self, 2))
    }
}

/// Reads one key.
private enum CrossSigningQuery: StoreQuery {
    /// By user and role.
    case one

    /// User and role.
    typealias Bindings = Parameters<UserNid, CrossSigningRole>
    /// The row.
    typealias Row = CrossSigningRow

    /// The SQL.
    var sql: StaticString { "SELECT public_key, signed_json, validity FROM cross_signing_key WHERE user_nid = ? AND usage = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Stores one key.
private enum CrossSigningWrite: StoreStatement {
    /// Insert or replace by user and role.
    case upsert

    /// User, role, public key, signed bytes and validity.
    typealias Bindings = Parameters<UserNid, CrossSigningRole, [UInt8], [UInt8], KeyValidity>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO cross_signing_key (user_nid, usage, public_key, signed_json, validity) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT (user_nid, usage) DO UPDATE SET
          public_key = excluded.public_key, signed_json = excluded.signed_json, validity = excluded.validity
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes one key.
private enum CrossSigningDelete: StoreStatement {
    /// By user and role.
    case role

    /// User and role.
    typealias Bindings = Parameters<UserNid, CrossSigningRole>

    /// The SQL.
    var sql: StaticString { "DELETE FROM cross_signing_key WHERE user_nid = ? AND usage = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
