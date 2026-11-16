import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore

/// A user's cross-signing identity made in the test, with objects signed as the spec requires (the self-signing
/// and user-signing keys signed by the master key over canonical JSON).
struct TestIdentity: Sendable {
    /// The user.
    let user: UserId
    /// The master key.
    let master: Ed25519PrivateKey
    /// The self-signing key.
    let selfSigning: Ed25519PrivateKey
    /// The user-signing key.
    let userSigning: Ed25519PrivateKey

    /// A fresh identity for `user`.
    init(user: UserId) throws {
        self.user = user
        master = try Ed25519PrivateKey.generate()
        selfSigning = try Ed25519PrivateKey.generate()
        userSigning = try Ed25519PrivateKey.generate()
    }

    /// An identity of `user` from these keys: a test that swaps one key of a published identity for another builds it so.
    init(user: UserId, master: Ed25519PrivateKey, selfSigning: Ed25519PrivateKey, userSigning: Ed25519PrivateKey) {
        self.user = user
        self.master = master
        self.selfSigning = selfSigning
        self.userSigning = userSigning
    }

    /// The secret `m.secret.send` carries for `key`: its seed, unpadded Base64.
    static func secret(of key: Ed25519PrivateKey) -> String {
        key.seed.withSecretBytes { Base64.encode($0) }
    }

    /// The key object of `usage` for `key`, signed by the master key unless it is the master key.
    func object(_ usage: String, _ key: Ed25519PrivateKey) throws -> JSONValue {
        let b64 = key.publicKey.base64
        let object: JSONValue = ["user_id": .string(user.rawValue), "usage": [.string(usage)], "keys": [JSONKey("ed25519:\(b64)"): .string(b64)]]
        guard usage != "master" else {
            return object
        }
        return try KeysResponse.signed(object, by: user, keyId: "ed25519:\(master.publicKey.base64)", with: master)
    }
}

/// Builds `/keys/query` answers with real signatures and applies them as the query kind's recording does.
enum KeysResponse {
    /// A device object for `device` of `user` with these keys, self-signed, and signed by `selfSigning` when given.
    static func device(
        _ device: DeviceId, of user: UserId, key: Ed25519PrivateKey, curve: Curve25519PrivateKey, signedBy selfSigning: Ed25519PrivateKey?
    ) throws -> JSONValue {
        let object: JSONValue = [
            "user_id": .string(user.rawValue), "device_id": .string(device.rawValue),
            "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"],
            "keys": [
                JSONKey("curve25519:\(device.rawValue)"): .string(curve.publicKey.base64), JSONKey("ed25519:\(device.rawValue)"): .string(key.publicKey.base64),
            ],
        ]
        let selfSigned = try signed(object, by: user, keyId: "ed25519:\(device.rawValue)", with: key)
        guard let selfSigning else {
            return selfSigned
        }
        return try signed(selfSigned, by: user, keyId: "ed25519:\(selfSigning.publicKey.base64)", with: selfSigning)
    }

    /// `object` with one more signature by `user`'s key `keyId`.
    static func signed(_ object: JSONValue, by user: UserId, keyId: String, with key: Ed25519PrivateKey) throws -> JSONValue {
        guard case .object(var members) = object else {
            return object
        }
        let signature = try key.sign(try SignedPayload.canonicalBytes(received: nil, built: object))
        var signatures: JSONObject
        if case .some(.object(let existing)) = members["signatures"] {
            signatures = existing
        } else {
            signatures = JSONObject()
        }
        var byUser: JSONObject
        if case .some(.object(let existing)) = signatures[JSONKey(user.rawValue)] {
            byUser = existing
        } else {
            byUser = JSONObject()
        }
        byUser[JSONKey(keyId)] = .string(signature.base64)
        signatures[JSONKey(user.rawValue)] = .object(byUser)
        members["signatures"] = .object(signatures)
        return .object(members)
    }

    /// The answer listing `devices` and the identities' keys (the user-signing key only for `own`).
    static func result(devices: [UserId: [DeviceId: JSONValue]], identities: [TestIdentity], own: UserId) throws -> DeviceKeysQueryResult {
        var deviceSection = JSONObject()
        for (user, listed) in devices {
            deviceSection[JSONKey(user.rawValue)] = .object(JSONObject(members: listed.map { JSONObject.Member(key: JSONKey($0.key.rawValue), value: $0.value) }))
        }
        var masters = JSONObject()
        var selfSigning = JSONObject()
        var userSigning = JSONObject()
        for identity in identities {
            masters[JSONKey(identity.user.rawValue)] = try identity.object("master", identity.master)
            selfSigning[JSONKey(identity.user.rawValue)] = try identity.object("self_signing", identity.selfSigning)
            if identity.user == own {
                userSigning[JSONKey(identity.user.rawValue)] = try identity.object("user_signing", identity.userSigning)
            }
        }
        let body: JSONValue = [
            "device_keys": .object(deviceSection), "master_keys": .object(masters), "self_signing_keys": .object(selfSigning),
            "user_signing_keys": .object(userSigning),
        ]
        return try DeviceKeysQueryResult(json: try JSONDocument.parse(body.encoded()).root)
    }

    /// Applies `result` to `users` in one transaction, as the recording of `e2ee.queryKeys` does.
    static func apply(_ result: DeviceKeysQueryResult, to users: [UserId], in store: E2EEStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            for user in users {
                let nid = try txn.intern(user)
                _ = try TrackedUserStore.track(user, nid: nid, in: &txn)
                _ = try TrackedUserStore.markDirty(user, nid: nid, in: &txn)
            }
            let batch = try TrackedUserStore.pendingQueries(limit: 250, in: txn).filter { users.contains($0.user) }
            _ = try DeviceQueryApplication.apply(result, to: batch, validation: .at(ServerInstant(milliseconds: 1_000)), in: &txn)
        }
    }
}
