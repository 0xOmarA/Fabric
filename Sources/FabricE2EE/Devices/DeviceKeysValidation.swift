package import FabricCore
package import FabricCrypto
package import FabricProtocol
internal import FabricJSON

/// The checks every `device_keys` object passes before Fabric stores or uses it (EI 1.14, 1.16).
///
/// The object must name the user and device it is listed under, carry one Ed25519 and one Curve25519 key named for
/// its own device ID, both valid keys, and be self-signed by that Ed25519 key over the canonical JSON of the bytes it
/// was received in, minus `signatures` and `unsigned` (backbone 8.4). Other entries of `keys` (named for another ID, or
/// of an algorithm Fabric does not know) are ignored, as other clients ignore them; the signature covers them all the
/// same. Anything else is refused with the reason, never repaired.
///
/// ```swift
/// switch DeviceKeysValidation.validate(object, listedAs: bob, device: deviceID) {
/// case .success(let device): ...
/// case .failure(let rejection): Log.crypto.notice("device keys refused: \(rejection.name)")
/// }
/// ```
package enum DeviceKeysValidation {
    /// Validates `object` as the device `device` of `owner`.
    package static func validate(
        _ object: DeviceKeysObject, listedAs owner: UserId, device: DeviceId
    ) -> Result<ValidatedDevice, DeviceKeysRejection> {
        guard object.userId == owner else {
            return .failure(.userMismatch)
        }
        guard object.deviceId == device else {
            return .failure(.deviceMismatch)
        }
        // Only the two keys named for the device count; any other entry (a key named for another ID, an algorithm Fabric
        // does not know) is covered by the signature and otherwise ignored, as other clients ignore it: refusing the
        // device for it kept the room's keys from a device whose own signature holds (the owner's report 9, 2026-11-22).
        let selfKey = KeyID(algorithm: .ed25519, identifier: device.rawValue)
        let identityKey = KeyID(algorithm: .curve25519, identifier: device.rawValue)
        guard object.keys.entries.count(where: { $0.id == selfKey }) == 1, object.keys.entries.count(where: { $0.id == identityKey }) == 1,
            let signingText = object.ed25519Key, let identityText = object.curve25519Key
        else {
            return .failure(.keysNotExactlyOnePair)
        }
        let signing: Ed25519PublicKey
        let identity: Curve25519PublicKey
        do {
            signing = try Ed25519PublicKey(base64: signingText)
            identity = try Curve25519PublicKey(base64: identityText)
        } catch {
            return .failure(.invalidKey(error))
        }
        guard let signatureText = object.signatures.signature(by: owner, key: selfKey) else {
            return .failure(.unsigned)
        }
        let signature: Ed25519Signature
        let covered: [UInt8]
        do {
            signature = try Ed25519Signature(base64: signatureText)
        } catch {
            return .failure(.invalidSignature)
        }
        do {
            covered = try object.signedBytes()
        } catch {
            return .failure(.uncanonical)
        }
        guard case .valid = signing.verifies(signature, over: covered) else {
            return .failure(.invalidSignature)
        }
        return .success(
            ValidatedDevice(
                owner: owner, id: device, ed25519: signing, curve25519: identity,
                signedJSON: object.received?.bytes ?? object.jsonValue().encoded()))
    }
}

/// A device whose keys passed `DeviceKeysValidation`.
package struct ValidatedDevice: Sendable, Equatable {
    /// The owner.
    package let owner: UserId
    /// The device ID.
    package let id: DeviceId
    /// The self-signing key of the device.
    package let ed25519: Ed25519PublicKey
    /// The identity key of the device.
    package let curve25519: Curve25519PublicKey
    /// The object's exact bytes (as received, or as Fabric built it).
    package let signedJSON: [UInt8]
}

/// Why a `device_keys` object was refused.
package enum DeviceKeysRejection: Error, Sendable, Equatable {
    /// `user_id` is not the user the object is listed under.
    case userMismatch
    /// `device_id` is not the device ID the object is listed under.
    case deviceMismatch
    /// The Ed25519 or the Curve25519 key named for the device is missing.
    case keysNotExactlyOnePair
    /// A key does not decode as a valid key.
    case invalidKey(KeyValidationError)
    /// No signature by the device's own key.
    case unsigned
    /// The self-signature does not verify.
    case invalidSignature
    /// The received bytes have no canonical form (duplicate keys, repaired strings).
    case uncanonical

    /// What is wrong, in words a person reading the account's own log understands.
    package var words: String {
        switch self {
        case .userMismatch: "its listing names another user"
        case .deviceMismatch: "its listing names another device (keys uploaded under another device ID)"
        case .keysNotExactlyOnePair: "its own keys are missing from its listing"
        case .invalidKey: "one of its keys is not a valid key"
        case .unsigned: "its listing is not signed by its own key"
        case .invalidSignature: "its own signature over its keys does not verify"
        case .uncanonical: "its signed listing has no canonical form (repeated members or broken text)"
        }
    }

    /// The case name, for logs.
    package var name: String {
        switch self {
        case .userMismatch: "userMismatch"
        case .deviceMismatch: "deviceMismatch"
        case .keysNotExactlyOnePair: "keysNotExactlyOnePair"
        case .invalidKey: "invalidKey"
        case .unsigned: "unsigned"
        case .invalidSignature: "invalidSignature"
        case .uncanonical: "uncanonical"
        }
    }
}
