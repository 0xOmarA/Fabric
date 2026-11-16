package import FabricCore
package import FabricJSON

/// The content of an `m.room.encrypted` event, in room or to-device (spec `m.room.encrypted.yaml`).
///
/// The shape follows the algorithm: Megolm events carry one ciphertext string, Olm events a map from the
/// recipient's Curve25519 key to a message. An algorithm Fabric does not support keeps the whole content
/// in `.unsupported`, so it can be shown as undecryptable and forwarded untouched.
package struct EncryptedEventContent: JSONCodable, Sendable, Hashable {
    /// The algorithm-specific part.
    package var payload: EncryptedPayload
    /// The unencrypted `m.relates_to` copy, when given and well formed; relations stay visible to servers.
    package var relatesTo: RelatesToContent?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An encrypted-event content.
    package init(
        payload: EncryptedPayload, relatesTo: RelatesToContent? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.payload = payload
        self.relatesTo = relatesTo
        self.extensions = extensions
    }

    /// Decodes an encrypted-event content; `algorithm` is required, and so is what the algorithm needs.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        let algorithm = try fields.required("algorithm", as: EncryptionAlgorithm.self)
        switch algorithm {
        case .megolmV1:
            payload = .megolm(try MegolmCiphertext.read(from: &fields))
        case .olmV1:
            payload = .olm(try OlmCiphertext.read(from: &fields))
        case .unknown(let name):
            payload = .unsupported(algorithm: name)
        }
        relatesTo = fields.lenient("m.relates_to", as: RelatesToContent.self)
        extensions = try fields.extensions()
    }

    /// Encodes the content.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("algorithm", payload.algorithm)
        payload.write(into: &writer)
        writer.writeIfPresent("m.relates_to", relatesTo)
        return writer.finish(extensions: extensions)
    }
}

/// The algorithm-specific part of an encrypted event.
package enum EncryptedPayload: Sendable, Hashable {
    /// A Megolm room message.
    case megolm(MegolmCiphertext)
    /// An Olm to-device message.
    case olm(OlmCiphertext)
    /// An algorithm Fabric does not support; the other members are in the content's `extensions`.
    case unsupported(algorithm: String)

    /// The algorithm of the payload.
    package var algorithm: EncryptionAlgorithm {
        switch self {
        case .megolm: .megolmV1
        case .olm: .olmV1
        case .unsupported(let name): .unknown(name)
        }
    }

    /// Writes the payload's members.
    fileprivate func write(into writer: inout ContentWriter) {
        switch self {
        case .megolm(let ciphertext): ciphertext.write(into: &writer)
        case .olm(let ciphertext): ciphertext.write(into: &writer)
        case .unsupported: break
        }
    }
}

/// The members of a Megolm `m.room.encrypted` content.
package struct MegolmCiphertext: Sendable, Hashable {
    /// The Megolm message as unpadded Base64.
    package var ciphertext: String
    /// The Curve25519 key of the sending device; deprecated, and absent from newer clients.
    package var senderKey: String?
    /// The ID of the sending device; deprecated, and absent from newer clients.
    package var deviceId: DeviceId?
    /// The Megolm session ID; deprecated, and absent from newer clients.
    package var sessionId: MegolmSessionId?

    /// A Megolm payload.
    package init(
        ciphertext: String, senderKey: String? = nil, deviceId: DeviceId? = nil, sessionId: MegolmSessionId? = nil
    ) {
        self.ciphertext = ciphertext
        self.senderKey = senderKey
        self.deviceId = deviceId
        self.sessionId = sessionId
    }

    /// Reads the members; `ciphertext` is required.
    fileprivate static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> MegolmCiphertext {
        MegolmCiphertext(
            ciphertext: try fields.required("ciphertext", as: String.self),
            senderKey: fields.lenient("sender_key", as: String.self),
            deviceId: fields.lenient("device_id", as: DeviceId.self),
            sessionId: fields.lenient("session_id", as: MegolmSessionId.self))
    }

    /// Writes the members.
    fileprivate func write(into writer: inout ContentWriter) {
        writer.write("ciphertext", ciphertext)
        writer.writeIfPresent("sender_key", senderKey)
        writer.writeIfPresent("device_id", deviceId)
        writer.writeIfPresent("session_id", sessionId)
    }
}

/// The members of an Olm `m.room.encrypted` content.
package struct OlmCiphertext: Sendable, Hashable {
    /// The Curve25519 key of the sending device.
    package var senderKey: String
    /// The messages by recipient Curve25519 key, in order.
    package var messages: [OlmMessageForDevice]

    /// An Olm payload.
    package init(senderKey: String, messages: [OlmMessageForDevice]) {
        self.senderKey = senderKey
        self.messages = messages
    }

    /// Reads the members; `sender_key` and the `ciphertext` map are required.
    fileprivate static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> OlmCiphertext {
        let senderKey = try fields.required("sender_key", as: String.self)
        guard let view = fields.member("ciphertext") else {
            throw JSONDecodingError(.missingKey("ciphertext"))
        }
        var messages: [OlmMessageForDevice] = []
        for member in try view.members() {
            do {
                messages.append(try OlmMessageForDevice(recipientKey: member.key.rawValue, json: member.value))
            } catch {
                throw error.prefixed(with: .key(member.key)).prefixed(with: .key("ciphertext"))
            }
        }
        fields.take("ciphertext")
        return OlmCiphertext(senderKey: senderKey, messages: messages)
    }

    /// Writes the members.
    fileprivate func write(into writer: inout ContentWriter) {
        writer.write("sender_key", senderKey)
        let members = messages.map { JSONObject.Member(key: JSONKey($0.recipientKey), value: $0.jsonValue()) }
        writer.write("ciphertext", JSONValue.object(JSONObject(members: members)))
    }
}

/// One Olm message addressed to one device.
package struct OlmMessageForDevice: Sendable, Hashable {
    /// The recipient's Curve25519 key.
    package var recipientKey: String
    /// The Olm message type: 0 for a pre-key message, 1 for a normal one.
    package var type: Int64
    /// The Olm message as Base64.
    package var body: String
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A message for a device.
    package init(recipientKey: String, type: Int64, body: String, extensions: JSONObject = JSONObject()) {
        self.recipientKey = recipientKey
        self.type = type
        self.body = body
        self.extensions = extensions
    }

    /// Decodes the object stored under `recipientKey`; `type` and `body` are required.
    package init(recipientKey: String, json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        self.recipientKey = recipientKey
        type = WireNumber.integer(try fields.required("type", as: Int64.self))
        body = try fields.required("body", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the message without its recipient key, which is the key it is stored under.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("type", type)
        writer.write("body", body)
        return writer.finish(extensions: extensions)
    }
}
