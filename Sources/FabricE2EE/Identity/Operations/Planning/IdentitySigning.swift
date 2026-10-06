internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Builds the signed objects identity operations publish (spec "Cross-signing", "Server-side key backups";
/// EI 1.27, 1.28): the cross-signing upload of generated keys, this device's signature by the self-signing key,
/// and backup `auth_data` signed by the master key and this device.
///
/// Every signature covers the canonical JSON of the object without `signatures` and `unsigned` (backbone 8.4),
/// so tuwunel and other clients verify it from the bytes as uploaded (L1 oracle); a received object keeps its
/// received bytes, so a member another client added stays covered.
enum IdentitySigning {
    /// The `POST /keys/device_signing/upload` body publishing `seeds` for `user`, with each public key: the
    /// self-signing and user-signing keys signed by the master key.
    static func identityUpload(for user: UserId, seeds: CrossSigningSeeds) throws(IdentitySigningError) -> GeneratedIdentity {
        let master = try key(seeds.master)
        let selfSigning = try key(seeds.selfSigning)
        let userSigning = try key(seeds.userSigning)
        let masterObject = keyObject(user: user, usage: "master", publicKey: master.publicKey.base64)
        let selfObject = try signed(keyObject(user: user, usage: "self_signing", publicKey: selfSigning.publicKey.base64), by: user, with: master)
        let userObject = try signed(keyObject(user: user, usage: "user_signing", publicKey: userSigning.publicKey.base64), by: user, with: master)
        let upload = JSONObject(members: [
            JSONObject.Member(key: "master_key", value: .object(masterObject)),
            JSONObject.Member(key: "self_signing_key", value: .object(selfObject)),
            JSONObject.Member(key: "user_signing_key", value: .object(userObject)),
        ])
        return GeneratedIdentity(
            master: master.publicKey.base64, selfSigning: selfSigning.publicKey.base64, userSigning: userSigning.publicKey.base64, upload: upload)
    }

    /// The `POST /keys/signatures/upload` body signing this device's stored `device_keys` with the self-signing
    /// key, and the signing key ID a read-back must find.
    static func deviceSignature(of device: OwnDevice, deviceKeys: [UInt8], selfSigning seed: PrivateKeyMaterial) throws(IdentitySigningError)
        -> DeviceSignature
    {
        let signer = try key(seed)
        guard let document = try? JSONDocument.parse(deviceKeys), case .object(let object) = try? document.root.value(),
            let covered = try? SignedPayload.canonicalBytes(received: document.root.raw, built: .null)
        else {
            throw .unsignable
        }
        let keyId = "ed25519:\(signer.publicKey.base64)"
        let signature = try sign(covered, with: signer)
        let signedObject = object.removing("unsigned").replacing(
            "signatures", with: .object(JSONObject(members: [member(device.user.rawValue, .object(JSONObject(members: [member(keyId, .string(signature))])))])))
        let body = JSONObject(members: [member(device.user.rawValue, .object(JSONObject(members: [member(device.device.rawValue, .object(signedObject))])))])
        return DeviceSignature(body: body, signer: keyId, misses: 0)
    }

    /// New backup `auth_data` for `publicKey`, signed by the master key (when held) and this device.
    static func backupAuthData(
        publicKey: String, own: OwnDevice, master: PrivateKeyMaterial?, deviceKey: Ed25519PrivateKey
    ) throws(IdentitySigningError) -> JSONObject {
        let unsigned = JSONObject(members: [member("public_key", .string(publicKey))])
        guard let covered = try? SignedPayload.canonicalBytes(received: nil, built: .object(unsigned)) else {
            throw .unsignable
        }
        var signatures: [JSONObject.Member] = []
        if let master {
            let masterKey = try key(master)
            signatures.append(member("ed25519:\(masterKey.publicKey.base64)", .string(try sign(covered, with: masterKey))))
        }
        signatures.append(member("ed25519:\(own.device.rawValue)", .string(try sign(covered, with: deviceKey))))
        return unsigned.replacing("signatures", with: .object(JSONObject(members: [member(own.user.rawValue, .object(JSONObject(members: signatures)))])))
    }

    /// `authData` with this account's master signature added and every other signature kept (EI 1.27 trust by
    /// key match), and the signing key ID.
    static func addingMasterSignature(to authData: JSONObject, user: UserId, master seed: PrivateKeyMaterial) throws(IdentitySigningError)
        -> SignedAuthData
    {
        let master = try key(seed)
        guard let covered = try? SignedPayload.canonicalBytes(received: nil, built: .object(authData)) else {
            throw .unsignable
        }
        let keyId = "ed25519:\(master.publicKey.base64)"
        let signature = try sign(covered, with: master)
        let existing: JSONObject =
            if case .some(.object(let object)) = authData["signatures"] { object } else { JSONObject() }
        let userSignatures: JSONObject =
            if case .some(.object(let object)) = existing[JSONKey(user.rawValue)] { object } else { JSONObject() }
        let signatures = existing.replacing(user.rawValue, with: .object(userSignatures.replacing(keyId, with: .string(signature))))
        return SignedAuthData(authData: authData.replacing("signatures", with: .object(signatures)), signer: keyId)
    }

    /// Whether `authData` carries a signature under `signer` by `user`.
    static func hasSignature(_ authData: JSONObject, user: UserId, signer: String) -> Bool {
        guard case .some(.object(let signatures)) = authData["signatures"], case .some(.object(let byUser)) = signatures[JSONKey(user.rawValue)]
        else {
            return false
        }
        return byUser[JSONKey(signer)] != nil
    }

    /// The Ed25519 key a seed stands for.
    static func key(_ seed: PrivateKeyMaterial) throws(IdentitySigningError) -> Ed25519PrivateKey {
        do {
            return try Ed25519PrivateKey(seed: seed.secret)
        } catch {
            throw .invalidKey
        }
    }

    /// A cross-signing key object of `usage` for `publicKey`.
    private static func keyObject(user: UserId, usage: String, publicKey: String) -> JSONObject {
        JSONObject(members: [
            member("user_id", .string(user.rawValue)), member("usage", .array([.string(usage)])),
            member("keys", .object(JSONObject(members: [member("ed25519:\(publicKey)", .string(publicKey))]))),
        ])
    }

    /// `object` signed by `user`'s key `signer`.
    private static func signed(_ object: JSONObject, by user: UserId, with signer: Ed25519PrivateKey) throws(IdentitySigningError) -> JSONObject {
        guard let covered = try? SignedPayload.canonicalBytes(received: nil, built: .object(object)) else {
            throw .unsignable
        }
        let signature = try sign(covered, with: signer)
        return object.replacing(
            "signatures",
            with: .object(JSONObject(members: [member(user.rawValue, .object(JSONObject(members: [member("ed25519:\(signer.publicKey.base64)", .string(signature))])))])))
    }

    /// The unpadded Base64 signature of `bytes`.
    private static func sign(_ bytes: [UInt8], with key: Ed25519PrivateKey) throws(IdentitySigningError) -> String {
        do {
            return try key.sign(bytes).base64
        } catch {
            throw .signingFailed
        }
    }

    /// One object member.
    private static func member(_ key: String, _ value: JSONValue) -> JSONObject.Member {
        JSONObject.Member(key: JSONKey(key), value: value)
    }
}

/// Auth data with an added signature, and the key ID that signed it.
struct SignedAuthData: Sendable, Equatable {
    /// The auth data to `PUT`.
    let authData: JSONObject
    /// The signing key ID.
    let signer: String
}

/// Object edits by key.
extension JSONObject {
    /// This object with `key` set to `value` (replacing an existing member).
    func replacing(_ key: String, with value: JSONValue) -> JSONObject {
        var copy = self
        copy[JSONKey(key)] = value
        return copy
    }

    /// This object without `key`.
    func removing(_ key: String) -> JSONObject {
        var copy = self
        copy[JSONKey(key)] = nil
        return copy
    }
}

/// Why an object could not be signed.
enum IdentitySigningError: Error, Sendable, Equatable {
    /// A seed that is not a valid Ed25519 key.
    case invalidKey
    /// The object has no canonical form.
    case unsignable
    /// The signing primitive refused.
    case signingFailed
}
