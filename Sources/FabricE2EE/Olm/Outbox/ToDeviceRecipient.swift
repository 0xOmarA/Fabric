package import FabricCore
package import FabricCrypto
package import FabricJSON

/// A device a to-device message is addressed to, with the keys Fabric holds for it (EI 1.15).
///
/// The identity key selects the Olm session and names the ciphertext entry; the signing key goes into the
/// Olm payload's `recipient_keys`, which the receiver checks against its own key (spec lines 1781 to 1842).
/// Payload JSON form: `{"user": id, "device": id, "curve": b64, "ed": b64}`.
///
/// ```swift
/// let recipient = ToDeviceRecipient(user: bob, device: stored)
/// ```
package struct ToDeviceRecipient: Sendable, Hashable, JSONCodable {
    /// The owner.
    package let user: UserId
    /// The device ID.
    package let device: DeviceId
    /// The device's identity key.
    package let curve25519: Curve25519PublicKey
    /// The device's signing key.
    package let ed25519: Ed25519PublicKey

    /// A recipient from its parts.
    package init(user: UserId, device: DeviceId, curve25519: Curve25519PublicKey, ed25519: Ed25519PublicKey) {
        self.user = user
        self.device = device
        self.curve25519 = curve25519
        self.ed25519 = ed25519
    }

    /// The stored device `device` of `user`.
    package init(user: UserId, device: StoredDevice) {
        self.init(user: user, device: device.id, curve25519: device.curve25519, ed25519: device.ed25519)
    }

    /// Decodes the payload form.
    package init(json: JSONView) throws(JSONDecodingError) {
        user = try json.decode(UserId.self, at: "user")
        device = try json.decode(DeviceId.self, at: "device")
        guard let curve = try? Curve25519PublicKey(base64: try json.decode(String.self, at: "curve")),
            let ed = try? Ed25519PublicKey(base64: try json.decode(String.self, at: "ed"))
        else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.recipient.keys")))
        }
        curve25519 = curve
        ed25519 = ed
    }

    /// Encodes the payload form.
    package func jsonValue() -> JSONValue {
        [
            "user": user.jsonValue(), "device": device.jsonValue(), "curve": .string(curve25519.base64),
            "ed": .string(ed25519.base64),
        ]
    }
}
