package import FabricCore
package import FabricJSON

/// The plaintext inside an Olm-encrypted to-device message (spec `olm_payload.yaml`, EI 1.15).
///
/// The addressing fields are strict: a payload that does not name its sender, recipient and both Ed25519
/// keys cannot be checked against the Olm session it arrived on. `sender_device_keys`, when present, must
/// decode as a device-keys object.
package struct OlmPayload: JSONCodable, Sendable, Hashable {
    /// The event type of the inner event, such as `m.room_key`.
    package var type: String
    /// The content of the inner event, kept as JSON until the type is decoded.
    package var content: JSONValue
    /// The user ID of the sender.
    package var sender: UserId
    /// The user ID of the recipient.
    package var recipient: UserId
    /// The recipient's signing key the sender expects, `ed25519`.
    package var recipientKeys: AlgorithmKeyMap
    /// The sender's signing key, `ed25519`.
    package var keys: AlgorithmKeyMap
    /// The sender's device keys, when it shares them.
    package var senderDeviceKeys: DeviceKeysObject?
    /// Members this type does not model, such as `room_id` of old clients, kept verbatim.
    package var extensions: JSONObject

    /// An Olm payload.
    package init(
        type: String, content: JSONValue, sender: UserId, recipient: UserId, recipientKeys: AlgorithmKeyMap,
        keys: AlgorithmKeyMap, senderDeviceKeys: DeviceKeysObject? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.type = type
        self.content = content
        self.sender = sender
        self.recipient = recipient
        self.recipientKeys = recipientKeys
        self.keys = keys
        self.senderDeviceKeys = senderDeviceKeys
        self.extensions = extensions
    }

    /// Decodes a payload; the addressing members are required, and the Ed25519 keys must be present.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        type = try fields.required("type", as: String.self)
        content = try fields.required("content", as: JSONValue.self)
        sender = try fields.required("sender", as: UserId.self)
        recipient = try fields.required("recipient", as: UserId.self)
        recipientKeys = try fields.required("recipient_keys", as: AlgorithmKeyMap.self)
        keys = try fields.required("keys", as: AlgorithmKeyMap.self)
        guard recipientKeys[.ed25519] != nil else {
            throw JSONDecodingError(path: [.key("recipient_keys")], failure: .missingKey("ed25519"))
        }
        guard keys[.ed25519] != nil else {
            throw JSONDecodingError(path: [.key("keys")], failure: .missingKey("ed25519"))
        }
        senderDeviceKeys = try fields.optional("sender_device_keys", as: DeviceKeysObject.self)
        extensions = try fields.extensions()
    }

    /// Encodes the payload.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("type", type)
        writer.write("content", content)
        writer.write("sender", sender)
        writer.write("recipient", recipient)
        writer.write("recipient_keys", recipientKeys)
        writer.write("keys", keys)
        writer.writeIfPresent("sender_device_keys", senderDeviceKeys)
        return writer.finish(extensions: extensions)
    }
}
