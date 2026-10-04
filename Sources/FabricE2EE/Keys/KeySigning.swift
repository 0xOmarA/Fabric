internal import FabricCore
package import FabricCrypto
package import FabricJSON
internal import FabricProtocol

/// Signs the key objects this device publishes (EI 1.13, backbone 8.4): its `device_keys` and its one-time
/// and fallback keys.
///
/// The signature covers the canonical JSON of the object without `signatures` and `unsigned`, made with the
/// device's Ed25519 key and filed under `signatures.<user>.ed25519:<device>`, so any server or peer verifies
/// it from the bytes as uploaded.
///
/// ```swift
/// let object = try KeySigning.signed(["key": .string(publicKey.base64)], by: own, with: secrets.signingKey)
/// ```
package enum KeySigning {
    /// `object` with its `signatures` member added.
    package static func signed(
        _ object: JSONObject, by device: OwnDevice, with key: Ed25519PrivateKey
    ) throws(KeySigningError) -> JSONValue {
        let covered: [UInt8]
        do {
            covered = try SignedPayload.canonicalBytes(received: nil, built: .object(object))
        } catch {
            throw .uncanonical
        }
        let signature: Ed25519Signature
        do {
            signature = try key.sign(covered)
        } catch {
            throw .signingFailed
        }
        let signatures = JSONObject(members: [
            JSONObject.Member(
                key: JSONKey(device.user.rawValue),
                value: .object(
                    JSONObject(members: [
                        JSONObject.Member(key: JSONKey("ed25519:\(device.device.rawValue)"), value: .string(signature.base64))
                    ])))
        ])
        var signed = object
        signed["signatures"] = .object(signatures)
        return .object(signed)
    }

    /// The signed `device_keys` object of this device: both algorithms, both keys named for the device.
    package static func deviceKeys(of secrets: OlmAccountSecrets, for device: OwnDevice) throws(KeySigningError) -> JSONValue {
        let keys = JSONObject(members: [
            JSONObject.Member(
                key: JSONKey("curve25519:\(device.device.rawValue)"), value: .string(secrets.identityKey.publicKey.base64)),
            JSONObject.Member(key: JSONKey("ed25519:\(device.device.rawValue)"), value: .string(secrets.signingKey.publicKey.base64)),
        ])
        let object = JSONObject(members: [
            JSONObject.Member(key: "user_id", value: .string(device.user.rawValue)),
            JSONObject.Member(key: "device_id", value: .string(device.device.rawValue)),
            JSONObject.Member(
                key: "algorithms",
                value: .array([.string(EncryptionAlgorithm.olmV1.wireValue), .string(EncryptionAlgorithm.megolmV1.wireValue)])),
            JSONObject.Member(key: "keys", value: .object(keys)),
        ])
        return try signed(object, by: device, with: secrets.signingKey)
    }

    /// A signed one-time or fallback key object for `publicKey` (`fallback: true` for a fallback key).
    package static func preKey(
        _ publicKey: Curve25519PublicKey, kind: PreKeyKind, by device: OwnDevice, with key: Ed25519PrivateKey
    ) throws(KeySigningError) -> JSONValue {
        let members: [JSONObject.Member] =
            switch kind {
            case .oneTime: [JSONObject.Member(key: "key", value: .string(publicKey.base64))]
            case .fallback:
                [JSONObject.Member(key: "key", value: .string(publicKey.base64)), JSONObject.Member(key: "fallback", value: .bool(true))]
            }
        return try signed(JSONObject(members: members), by: device, with: key)
    }
}

/// A new device identity: the Olm account row to store at device creation (EI 1.12, 1.13).
package enum DeviceIdentity {
    /// Generates the device's long-term keys and its signed `device_keys`.
    package static func generate(for device: OwnDevice) throws(KeySigningError) -> NewOlmAccount {
        let secrets: OlmAccountSecrets
        do {
            secrets = try OlmAccountSecrets.generate()
        } catch {
            throw .keyGenerationFailed
        }
        return NewOlmAccount(secrets: secrets, deviceKeys: try KeySigning.deviceKeys(of: secrets, for: device).encoded())
    }
}

/// Why a key object could not be signed or generated.
package enum KeySigningError: Error, Sendable, Equatable {
    /// The object has no canonical form (a Fabric bug: Fabric builds it).
    case uncanonical
    /// The signing primitive refused.
    case signingFailed
    /// Key generation failed.
    case keyGenerationFailed
}
