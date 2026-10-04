package import FabricCore
package import FabricCrypto
package import FabricJSON
package import FabricStore

/// Builds what one Olm-encrypted to-device message carries (EI 1.15, spec lines 1781 to 1842): the plaintext
/// payload with its addressing and this device's signed keys, and the `m.room.encrypted` content around the
/// ciphertext.
///
/// The payload names the sender, the recipient, the recipient's signing key and this device's signing key,
/// so the receiver can bind the Olm channel to the identities it believes it has; `sender_device_keys` lets a
/// receiver that has not fetched this device's list yet attribute the message. `sender_device`, which the
/// spec no longer lists, is sent as well: receivers of the libolm era (matrix-nio among them) refuse an
/// `m.dummy` without it, and a repaired channel must reach them. The inner content carries
/// `app.fabric.trace` and `org.matrix.msgid` (same value) so a share can be followed across devices and
/// clients (backbone 7.4, Law 23).
///
/// ```swift
/// let bytes = OlmEnvelope.payload(type: "m.room_key", content: content, trace: trace, from: own, to: recipient)
/// let content = OlmEnvelope.content(from: own.curve25519, to: recipient.curve25519, message: encrypted.message)
/// ```
package enum OlmEnvelope {
    /// The algorithm name of Olm to-device messages.
    package static let algorithm = "m.olm.v1.curve25519-aes-sha2"
    /// The wire type of Olm to-device messages.
    package static let encryptedType = "m.room.encrypted"

    /// The plaintext bytes of `type` with `content` from `sender` to `recipient`.
    package static func payload(
        type: EventType, content: JSONValue, trace: TraceID, from sender: OwnDeviceKeys, to recipient: ToDeviceRecipient
    ) -> [UInt8] {
        var inner = content
        if case .object(var object) = content {
            object["app.fabric.trace"] = .string(trace.description)
            object["org.matrix.msgid"] = .string(trace.description)
            inner = .object(object)
        }
        let payload = JSONObject(members: [
            JSONObject.Member(key: "type", value: type.jsonValue()),
            JSONObject.Member(key: "content", value: inner),
            JSONObject.Member(key: "sender", value: sender.device.user.jsonValue()),
            JSONObject.Member(key: "sender_device", value: sender.device.device.jsonValue()),
            JSONObject.Member(key: "recipient", value: recipient.user.jsonValue()),
            JSONObject.Member(key: "recipient_keys", value: ["ed25519": .string(recipient.ed25519.base64)]),
            JSONObject.Member(key: "keys", value: ["ed25519": .string(sender.ed25519.base64)]),
            JSONObject.Member(key: "sender_device_keys", value: sender.deviceKeys),
        ])
        return JSONValue.object(payload).encoded()
    }

    /// The `m.room.encrypted` content of `message` from the device with identity key `sender` to the one with
    /// identity key `recipient`.
    package static func content(
        from sender: Curve25519PublicKey, to recipient: Curve25519PublicKey, message: FabricCrypto.OlmCiphertext
    ) -> JSONValue {
        let entry: JSONValue = ["type": .number(JSONNumber(message.type.wire)), "body": .string(message.base64)]
        return [
            "algorithm": .string(algorithm), "sender_key": .string(sender.base64),
            "ciphertext": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(recipient.base64), value: entry)])),
        ]
    }
}

/// This device's public keys as its Olm payloads name them.
package struct OwnDeviceKeys: Sendable {
    /// The device.
    package let device: OwnDevice
    /// The identity key.
    package let curve25519: Curve25519PublicKey
    /// The signing key.
    package let ed25519: Ed25519PublicKey
    /// The signed `device_keys` object, sent as `sender_device_keys`.
    package let deviceKeys: JSONValue

    /// The keys of `account` for `device`; stored device keys that do not parse are a corrupt row.
    package init(device: OwnDevice, account: StoredOlmAccount) throws(StoreFailure) {
        guard let document = try? JSONDocument.parse(account.deviceKeys), let deviceKeys = try? document.root.value() else {
            throw .corruptRow(RowLocation(module: .e2ee, column: "olm_account.device_keys", defect: .outOfRange))
        }
        self.device = device
        curve25519 = account.secrets.identityKey.publicKey
        ed25519 = account.secrets.signingKey.publicKey
        self.deviceKeys = deviceKeys
    }
}
