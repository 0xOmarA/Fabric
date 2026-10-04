package import FabricCore
package import FabricCrypto
package import FabricJSON

/// The device that sent an Olm-encrypted to-device message, as far as this device can establish it (EI 1.16
/// step 4, E4): the device row whose identity key is the session's and whose user is the event's sender, or,
/// while that list is not fetched yet, the keys the message claimed. Nothing is dropped for lack of a device
/// list (element-web#24682); the evidence is upgraded when the list arrives.
///
/// Its JSON form is the `provenance_ref` payload of a session received directly:
/// `{"device": id, "curve": b64, "ed": b64}` or `{"pending": true, "curve": b64, "ed": b64}`.
package enum SenderEvidence: Sendable, Hashable {
    /// A stored device of the sender with these keys.
    case device(DeviceId, curve25519: Curve25519PublicKey, ed25519: Ed25519PublicKey)
    /// No stored device yet: the session's identity key and the claimed signing key.
    case pendingDevice(curve25519: Curve25519PublicKey, claimedEd25519: Ed25519PublicKey)

    /// The sending device's identity key.
    package var curve25519: Curve25519PublicKey {
        switch self {
        case .device(_, let curve, _), .pendingDevice(let curve, _): curve
        }
    }

    /// The signing key the evidence holds.
    package var ed25519: Ed25519PublicKey {
        switch self {
        case .device(_, _, let ed), .pendingDevice(_, let ed): ed
        }
    }

    /// The JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .device(let device, let curve, let ed):
            ["device": device.jsonValue(), "curve": .string(curve.base64), "ed": .string(ed.base64)]
        case .pendingDevice(let curve, let ed):
            ["pending": true, "curve": .string(curve.base64), "ed": .string(ed.base64)]
        }
    }
}
