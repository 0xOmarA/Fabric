import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore

/// A user's devices and cross-signing identity, built and signed here and stored as a `/keys/query` answer
/// would store them.
struct UnitCrossSigning {
    /// The user.
    let user: UserId
    /// The master key.
    let master: Ed25519PrivateKey
    /// The self-signing key.
    let selfSigning: Ed25519PrivateKey

    /// A new identity of `user`.
    static func create(for user: UserId) throws -> UnitCrossSigning {
        UnitCrossSigning(user: user, master: try Ed25519PrivateKey.generate(), selfSigning: try Ed25519PrivateKey.generate())
    }

    /// The `device_keys` of `device` with `secrets`, self-signed, and signed by the self-signing key when
    /// `crossSigned`; with `forgedBy`, the signature filed under the self-signing key's ID is made by that other key, as
    /// a server that added a device would forge it.
    func deviceKeys(_ device: DeviceId, secrets: OlmAccountSecrets, crossSigned: Bool, forgedBy forger: Ed25519PrivateKey? = nil) throws
        -> DeviceKeysObject
    {
        let own = OwnDevice(user: user, device: device, account: try AccountKey("00000000000000000000000000000000"))
        let signed = try KeySigning.deviceKeys(of: secrets, for: own)
        let object = try DeviceKeysObject(json: try JSONDocument.parse(signed.encoded()).root)
        guard crossSigned, case .object(var value) = signed, case .object(var signatures)? = value["signatures"],
            case .object(var mine)? = signatures[JSONKey(user.rawValue)]
        else {
            return object
        }
        mine[JSONKey("ed25519:\(selfSigning.publicKey.base64)")] = .string(try (forger ?? selfSigning).sign(try object.signedBytes()).base64)
        signatures[JSONKey(user.rawValue)] = .object(mine)
        value["signatures"] = .object(signatures)
        return try DeviceKeysObject(json: try JSONDocument.parse(JSONValue.object(value).encoded()).root)
    }

    /// Stores the identity's keys and `devices` in `txn`; with `selfSigningSignedBy`, the self-signing key's signature
    /// filed under the master key's ID is made by that other key.
    func install(_ devices: [DeviceKeysObject], selfSigningSignedBy forger: Ed25519PrivateKey? = nil, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let nid = try txn.intern(user)
        guard let master = try? masterObject(), let selfSigning = try? selfSigningObject(signedBy: forger ?? self.master) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "cross-signing objects"))
        }
        try CrossSigningKeys.store(
            ListedCrossSigningKeys(master: master, selfSigning: selfSigning, userSigning: nil), of: user, nid: nid, in: &txn)
        for object in devices {
            guard case .success(let valid) = DeviceKeysValidation.validate(object, listedAs: user, device: object.deviceId) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "device refused"))
            }
            _ = try DeviceStore.upsertListed(valid, user: nid, in: &txn)
        }
    }

    /// Records the identity's master key as verified by this store (as a verification or an unlock leaves it), so the
    /// store trusts the user's devices the self-signing key signed; call it after `install`. Without it an own
    /// identity is one the server published and this Mac never checked.
    func markVerifiedHere(in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .written = try IdentityPins.markVerified(user, master: master.publicKey, in: &txn) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "master key not stored"))
        }
    }

    /// The master key object.
    private func masterObject() throws -> CrossSigningKeyObject {
        let key = master.publicKey.base64
        let value: JSONValue = ["user_id": user.jsonValue(), "usage": ["master"], "keys": [JSONKey("ed25519:\(key)"): .string(key)]]
        return try CrossSigningKeyObject(json: try JSONDocument.parse(value.encoded()).root)
    }

    /// The self-signing key object, its signature under the master key's ID made by `signer`.
    private func selfSigningObject(signedBy signer: Ed25519PrivateKey) throws -> CrossSigningKeyObject {
        let key = selfSigning.publicKey.base64
        let unsigned: JSONValue = [
            "user_id": user.jsonValue(), "usage": ["self_signing"], "keys": [JSONKey("ed25519:\(key)"): .string(key)],
        ]
        let covered = try CrossSigningKeyObject(json: try JSONDocument.parse(unsigned.encoded()).root).signedBytes()
        let signed: JSONValue = [
            "user_id": user.jsonValue(), "usage": ["self_signing"], "keys": [JSONKey("ed25519:\(key)"): .string(key)],
            "signatures": [JSONKey(user.rawValue): [JSONKey("ed25519:\(master.publicKey.base64)"): .string(try signer.sign(covered).base64)]],
        ]
        return try CrossSigningKeyObject(json: try JSONDocument.parse(signed.encoded()).root)
    }
}
