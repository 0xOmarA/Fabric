import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore

/// Another device of an account, as vodozemac runs it: its Olm account is a vodozemac twin of secrets Fabric
/// generated (so the test can sign its `device_keys` object), and every Olm message it sends is vodozemac's.
struct OwnOtherDevice: Sendable {
    /// The vodozemac side, which encrypts to-device events.
    let vodozemac: VodozemacDevice
    /// The account's secrets (the signing key signs the device keys).
    let secrets: OlmAccountSecrets

    /// A new device `device` of `user` in `oracle`.
    static func create(_ oracle: Vodozemac, user: UserId, device: DeviceId) async throws -> OwnOtherDevice {
        let secrets = try OlmAccountSecrets.generate()
        let twin = try await oracle.twinAccount(of: secrets, oneTimeKeys: [])
        return OwnOtherDevice(
            vodozemac: VodozemacDevice(
                oracle: oracle, user: user, device: device, account: twin.handle, curve25519: secrets.identityKey.publicKey,
                ed25519: secrets.signingKey.publicKey, oneTimeKeys: []),
            secrets: secrets)
    }

    /// Its `device_keys` object, self-signed, and also signed by `selfSigning` when given.
    func deviceKeys(signedBy selfSigning: Ed25519PrivateKey?) throws -> DeviceKeysObject {
        let user = vodozemac.user.rawValue
        let id = vodozemac.device.rawValue
        let unsigned: JSONValue = [
            "user_id": .string(user), "device_id": .string(id),
            "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"],
            "keys": [
                JSONKey("curve25519:\(id)"): .string(vodozemac.curve25519.base64), JSONKey("ed25519:\(id)"): .string(vodozemac.ed25519.base64),
            ],
            "signatures": .object(JSONObject()),
        ]
        let covered = try DeviceKeysObject(json: try JSONDocument.parse(unsigned.encoded()).root).signedBytes()
        var signatures = JSONObject(members: [
            JSONObject.Member(key: JSONKey("ed25519:\(id)"), value: .string(try secrets.signingKey.sign(covered).base64))
        ])
        if let selfSigning {
            signatures[JSONKey("ed25519:\(selfSigning.publicKey.base64)")] = .string(try selfSigning.sign(covered).base64)
        }
        guard case .object(var object) = unsigned else {
            return try DeviceKeysObject(json: try JSONDocument.parse(unsigned.encoded()).root)
        }
        object["signatures"] = [JSONKey(user): .object(signatures)]
        return try DeviceKeysObject(json: try JSONDocument.parse(JSONValue.object(object).encoded()).root)
    }
}

/// An account's cross-signing identity: a master key and a self-signing key it signed.
struct CrossSigningIdentity: Sendable {
    /// The user.
    let user: UserId
    /// The master key.
    let master: Ed25519PrivateKey
    /// The self-signing key.
    let selfSigning: Ed25519PrivateKey

    /// A new identity of `user`.
    static func create(for user: UserId) throws -> CrossSigningIdentity {
        CrossSigningIdentity(user: user, master: try Ed25519PrivateKey.generate(), selfSigning: try Ed25519PrivateKey.generate())
    }

    /// Stores the identity's public keys and `devices` in `device`'s store as a `/keys/query` answer would.
    func install(_ devices: [DeviceKeysObject], in device: DecryptionDevice) async throws {
        let listed = ListedCrossSigningKeys(master: try masterObject(), selfSigning: try selfSigningObject(), userSigning: nil)
        let validated = try devices.map { object in
            guard case .success(let valid) = DeviceKeysValidation.validate(object, listedAs: user, device: object.deviceId) else {
                throw CrossSigningSetupError.deviceRefused
            }
            return valid
        }
        let user = self.user
        try await device.core.write { txn throws(StoreFailure) in
            let nid = try txn.intern(user)
            try CrossSigningKeys.store(listed, of: user, nid: nid, in: &txn)
            for valid in validated {
                _ = try DeviceStore.upsertListed(valid, user: nid, in: &txn)
            }
        }
    }

    /// Records the identity's master key as verified by `device` (as a verification with another device of the account
    /// leaves it); call it after `install`. Without it the identity is one the server published and this Mac never
    /// checked, and no own device it signs is trusted (C64).
    func markVerifiedHere(in device: DecryptionDevice) async throws {
        let user = self.user
        let master = self.master.publicKey
        let written = try await device.core.write { txn throws(StoreFailure) in try IdentityPins.markVerified(user, master: master, in: &txn) }
        guard written == .written else {
            throw CrossSigningSetupError.masterNotStored
        }
    }

    /// The master key object.
    private func masterObject() throws -> CrossSigningKeyObject {
        let key = master.publicKey.base64
        let value: JSONValue = [
            "user_id": user.jsonValue(), "usage": ["master"], "keys": [JSONKey("ed25519:\(key)"): .string(key)],
        ]
        return try CrossSigningKeyObject(json: try JSONDocument.parse(value.encoded()).root)
    }

    /// The self-signing key object, signed by the master key.
    private func selfSigningObject() throws -> CrossSigningKeyObject {
        let key = selfSigning.publicKey.base64
        let unsigned: JSONValue = [
            "user_id": user.jsonValue(), "usage": ["self_signing"], "keys": [JSONKey("ed25519:\(key)"): .string(key)],
        ]
        let covered = try CrossSigningKeyObject(json: try JSONDocument.parse(unsigned.encoded()).root).signedBytes()
        guard case .object(var object) = unsigned else {
            throw CrossSigningSetupError.deviceRefused
        }
        object["signatures"] = [
            JSONKey(user.rawValue): [JSONKey("ed25519:\(master.publicKey.base64)"): .string(try master.sign(covered).base64)]
        ]
        return try CrossSigningKeyObject(json: try JSONDocument.parse(JSONValue.object(object).encoded()).root)
    }
}

/// Why the cross-signing setup failed.
enum CrossSigningSetupError: Error {
    /// Fabric's validation refused a device object the setup built.
    case deviceRefused
    /// The store held no master key equal to the identity's to mark verified.
    case masterNotStored
}
