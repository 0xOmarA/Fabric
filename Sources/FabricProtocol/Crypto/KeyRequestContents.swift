package import FabricCore
package import FabricJSON

/// The content of an `m.room_key_request` to-device event.
package struct RoomKeyRequestContent: JSONCodable, Sendable, Hashable {
    /// Whether this asks for a key or cancels an earlier ask.
    package var action: KeyRequestAction
    /// The device that asks.
    package var requestingDeviceId: DeviceId
    /// The ID that ties a cancellation to its request.
    package var requestId: String
    /// The session asked for; absent in a cancellation.
    package var body: RequestedSession?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A key request.
    package init(
        action: KeyRequestAction, requestingDeviceId: DeviceId, requestId: String, body: RequestedSession? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.action = action
        self.requestingDeviceId = requestingDeviceId
        self.requestId = requestId
        self.body = body
        self.extensions = extensions
    }

    /// Decodes a key request; the action, device and request ID are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        action = try fields.required("action", as: KeyRequestAction.self)
        requestingDeviceId = try fields.required("requesting_device_id", as: DeviceId.self)
        requestId = try fields.required("request_id", as: String.self)
        body = fields.lenient("body", as: RequestedSession.self)
        extensions = try fields.extensions()
    }

    /// Encodes the key request.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("action", action)
        writer.write("requesting_device_id", requestingDeviceId)
        writer.write("request_id", requestId)
        writer.writeIfPresent("body", body)
        return writer.finish(extensions: extensions)
    }
}

/// The `body` of a key request: which session is asked for.
package struct RequestedSession: JSONCodable, Sendable, Hashable {
    /// The encryption algorithm of the session.
    package var algorithm: EncryptionAlgorithm
    /// The room the session is for.
    package var roomId: RoomId
    /// The Curve25519 key of the session's creator, when given.
    package var senderKey: String?
    /// The session ID.
    package var sessionId: MegolmSessionId
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A requested session.
    package init(
        algorithm: EncryptionAlgorithm, roomId: RoomId, senderKey: String? = nil, sessionId: MegolmSessionId,
        extensions: JSONObject = JSONObject()
    ) {
        self.algorithm = algorithm
        self.roomId = roomId
        self.senderKey = senderKey
        self.sessionId = sessionId
        self.extensions = extensions
    }

    /// Decodes a requested session; the algorithm, room and session are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        algorithm = try fields.required("algorithm", as: EncryptionAlgorithm.self)
        roomId = try fields.required("room_id", as: RoomId.self)
        senderKey = fields.lenient("sender_key", as: String.self)
        sessionId = try fields.required("session_id", as: MegolmSessionId.self)
        extensions = try fields.extensions()
    }

    /// Encodes the requested session.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("algorithm", algorithm)
        writer.write("room_id", roomId)
        writer.writeIfPresent("sender_key", senderKey)
        writer.write("session_id", sessionId)
        return writer.finish(extensions: extensions)
    }
}

/// The `action` of a key or secret request.
package enum KeyRequestAction: OpenStringEnum {
    /// `request`.
    case request
    /// `request_cancellation`.
    case requestCancellation
    /// An action a later spec adds.
    case unknown(String)

    /// The known actions.
    package static var knownCases: [KeyRequestAction] { [.request, .requestCancellation] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .request: "request"
        case .requestCancellation: "request_cancellation"
        case .unknown(let value): value
        }
    }
}

/// The content of an `m.secret.request` to-device event.
package struct SecretRequestContent: JSONCodable, Sendable, Hashable {
    /// Whether this asks for a secret or cancels an earlier ask.
    package var action: KeyRequestAction
    /// The device that asks.
    package var requestingDeviceId: DeviceId
    /// The ID that ties a cancellation to its request.
    package var requestId: String
    /// The name of the secret asked for; absent in a cancellation.
    package var name: SecretName?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A secret request.
    package init(
        action: KeyRequestAction, requestingDeviceId: DeviceId, requestId: String, name: SecretName? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.action = action
        self.requestingDeviceId = requestingDeviceId
        self.requestId = requestId
        self.name = name
        self.extensions = extensions
    }

    /// Decodes a secret request; the action, device and request ID are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        action = try fields.required("action", as: KeyRequestAction.self)
        requestingDeviceId = try fields.required("requesting_device_id", as: DeviceId.self)
        requestId = try fields.required("request_id", as: String.self)
        name = fields.lenient("name", as: SecretName.self)
        extensions = try fields.extensions()
    }

    /// Encodes the secret request.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("action", action)
        writer.write("requesting_device_id", requestingDeviceId)
        writer.write("request_id", requestId)
        writer.writeIfPresent("name", name)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.secret.send` to-device event.
package struct SecretSendContent: JSONCodable, Sendable, Hashable {
    /// The request this answers.
    package var requestId: String
    /// The secret, as the sender wrote it.
    package var secret: String
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A secret answer.
    package init(requestId: String, secret: String, extensions: JSONObject = JSONObject()) {
        self.requestId = requestId
        self.secret = secret
        self.extensions = extensions
    }

    /// Decodes a secret answer; both members are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        requestId = try fields.required("request_id", as: String.self)
        secret = try fields.required("secret", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the secret answer.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("request_id", requestId)
        writer.write("secret", secret)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.room_key_bundle` to-device event: where to fetch a bundle of room keys.
package struct RoomKeyBundleContent: JSONCodable, Sendable, Hashable {
    /// The room the bundle is for.
    package var roomId: RoomId
    /// The encrypted bundle file.
    package var file: EncryptedFile
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A bundle notice.
    package init(roomId: RoomId, file: EncryptedFile, extensions: JSONObject = JSONObject()) {
        self.roomId = roomId
        self.file = file
        self.extensions = extensions
    }

    /// Decodes a bundle notice; the room and file are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        roomId = try fields.required("room_id", as: RoomId.self)
        file = try fields.required("file", as: EncryptedFile.self)
        extensions = try fields.extensions()
    }

    /// Encodes the bundle notice.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("room_id", roomId)
        writer.write("file", file)
        return writer.finish(extensions: extensions)
    }
}

/// The decrypted contents of a room-key bundle file (spec `room_key_bundle.yaml`).
package struct RoomKeyBundle: JSONCodable, Sendable, Hashable {
    /// The sessions in the bundle.
    package var roomKeys: [BundledSession]
    /// Notices about sessions the sender withheld.
    package var withheld: [RoomKeyWithheldContent]?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A bundle.
    package init(
        roomKeys: [BundledSession], withheld: [RoomKeyWithheldContent]? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.roomKeys = roomKeys
        self.withheld = withheld
        self.extensions = extensions
    }

    /// Decodes a bundle; `room_keys` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        roomKeys = try fields.required("room_keys", as: [BundledSession].self)
        withheld = fields.lenient("withheld", as: [RoomKeyWithheldContent].self)
        extensions = try fields.extensions()
    }

    /// Encodes the bundle.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("room_keys", roomKeys)
        writer.writeIfPresent("withheld", withheld)
        return writer.finish(extensions: extensions)
    }
}

/// One session of a room-key bundle.
package struct BundledSession: JSONCodable, Sendable, Hashable {
    /// The encryption algorithm of the session.
    package var algorithm: EncryptionAlgorithm
    /// The room the session is for.
    package var roomId: RoomId
    /// The Curve25519 key of the session's creator.
    package var senderKey: String
    /// The session ID.
    package var sessionId: MegolmSessionId
    /// The session key as unpadded Base64.
    package var sessionKey: String
    /// The signing keys the creator claimed.
    package var senderClaimedKeys: AlgorithmKeyMap?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A bundled session.
    package init(
        algorithm: EncryptionAlgorithm, roomId: RoomId, senderKey: String, sessionId: MegolmSessionId,
        sessionKey: String, senderClaimedKeys: AlgorithmKeyMap? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.algorithm = algorithm
        self.roomId = roomId
        self.senderKey = senderKey
        self.sessionId = sessionId
        self.sessionKey = sessionKey
        self.senderClaimedKeys = senderClaimedKeys
        self.extensions = extensions
    }

    /// Decodes a bundled session; its identity and key material are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        algorithm = try fields.required("algorithm", as: EncryptionAlgorithm.self)
        roomId = try fields.required("room_id", as: RoomId.self)
        senderKey = try fields.required("sender_key", as: String.self)
        sessionId = try fields.required("session_id", as: MegolmSessionId.self)
        sessionKey = try fields.required("session_key", as: String.self)
        senderClaimedKeys = fields.lenient("sender_claimed_keys", as: AlgorithmKeyMap.self)
        extensions = try fields.extensions()
    }

    /// Encodes the bundled session.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("algorithm", algorithm)
        writer.write("room_id", roomId)
        writer.write("sender_key", senderKey)
        writer.write("session_id", sessionId)
        writer.write("session_key", sessionKey)
        writer.writeIfPresent("sender_claimed_keys", senderClaimedKeys)
        return writer.finish(extensions: extensions)
    }
}
