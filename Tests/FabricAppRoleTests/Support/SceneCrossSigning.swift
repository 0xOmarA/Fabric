import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore

/// A user's devices and cross-signing identity, built and signed here and stored as a `/keys/query` answer
/// would store them (FabricRuntimeTests' `UnitCrossSigning`, for the app role's scenes).
struct SceneCrossSigning {
    /// The user.
    let user: UserId
    /// The master key.
    let master: Ed25519PrivateKey
    /// The self-signing key.
    let selfSigning: Ed25519PrivateKey

    /// A new identity of `user`.
    static func create(for user: UserId) throws -> SceneCrossSigning {
        SceneCrossSigning(user: user, master: try Ed25519PrivateKey.generate(), selfSigning: try Ed25519PrivateKey.generate())
    }

    /// The `device_keys` of `device` with `secrets`, self-signed, and signed by the self-signing key when
    /// `crossSigned`.
    func deviceKeys(_ device: DeviceId, secrets: OlmAccountSecrets, crossSigned: Bool) throws -> DeviceKeysObject {
        let own = OwnDevice(user: user, device: device, account: try AccountKey("00000000000000000000000000000000"))
        let signed = try KeySigning.deviceKeys(of: secrets, for: own)
        let object = try DeviceKeysObject(json: try JSONDocument.parse(signed.encoded()).root)
        guard crossSigned, case .object(var value) = signed, case .object(var signatures)? = value["signatures"],
            case .object(var mine)? = signatures[JSONKey(user.rawValue)]
        else {
            return object
        }
        mine[JSONKey("ed25519:\(selfSigning.publicKey.base64)")] = .string(try selfSigning.sign(try object.signedBytes()).base64)
        signatures[JSONKey(user.rawValue)] = .object(mine)
        value["signatures"] = .object(signatures)
        return try DeviceKeysObject(json: try JSONDocument.parse(JSONValue.object(value).encoded()).root)
    }

    /// Stores the identity's keys and `devices` in `txn`.
    func install(_ devices: [DeviceKeysObject], in txn: inout WriteTransaction) throws(StoreFailure) {
        let nid = try txn.intern(user)
        guard let master = try? masterObject(), let selfSigning = try? selfSigningObject() else {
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

    /// The master key object.
    private func masterObject() throws -> CrossSigningKeyObject {
        let key = master.publicKey.base64
        let value: JSONValue = ["user_id": user.jsonValue(), "usage": ["master"], "keys": [JSONKey("ed25519:\(key)"): .string(key)]]
        return try CrossSigningKeyObject(json: try JSONDocument.parse(value.encoded()).root)
    }

    /// The self-signing key object, signed by the master key.
    private func selfSigningObject() throws -> CrossSigningKeyObject {
        let key = selfSigning.publicKey.base64
        let unsigned: JSONValue = [
            "user_id": user.jsonValue(), "usage": ["self_signing"], "keys": [JSONKey("ed25519:\(key)"): .string(key)],
        ]
        let covered = try CrossSigningKeyObject(json: try JSONDocument.parse(unsigned.encoded()).root).signedBytes()
        let signed: JSONValue = [
            "user_id": user.jsonValue(), "usage": ["self_signing"], "keys": [JSONKey("ed25519:\(key)"): .string(key)],
            "signatures": [JSONKey(user.rawValue): [JSONKey("ed25519:\(master.publicKey.base64)"): .string(try master.sign(covered).base64)]],
        ]
        return try CrossSigningKeyObject(json: try JSONDocument.parse(signed.encoded()).root)
    }
}

extension AppScene {
    /// Stores a cross-signing identity of the account's user and a second device `PHONE` it signs in `account`'s store,
    /// as an earlier owner would have: the own device a key request asks (EI 1.22), without which none is opened. With
    /// `thisMac` `.verified` the store's own device is listed as signed by the same identity too, as once the phone
    /// verified this Mac; `.unverified` leaves it unsigned, as right after signing in.
    func installCrossSignedOwnDevice(account: AccountKey, thisMac: SceneMacTrust) async throws {
        let identity = try SceneCrossSigning.create(for: Self.me)
        let phone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        let secrets = try OlmAccountSecrets.generate()
        try await writeAsOwner(of: account, projections: false) { txn throws(StoreFailure) in
            switch thisMac {
            case .unverified:
                try identity.install([phone], in: &txn)
            case .verified:
                guard case .bound(let own) = try IdentityBindingStore.device(in: txn),
                    let mac = try? identity.deviceKeys(own, secrets: secrets, crossSigned: true)
                else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the store names no own device"))
                }
                try identity.install([phone, mac], in: &txn)
                guard case .written = try IdentityPins.markVerified(Self.me, master: identity.master.publicKey, in: &txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "master key not stored"))
                }
            }
        }
    }
}

/// Whether a scene's own device is verified as a verification with another device of the account leaves it: signed by
/// its user's self-signing key, and that identity's master key recorded as verified here (a signature under a master key
/// this Mac never checked counts for nothing, C64).
enum SceneMacTrust: Sendable {
    /// Signed.
    case verified
    /// Not signed.
    case unverified
}
