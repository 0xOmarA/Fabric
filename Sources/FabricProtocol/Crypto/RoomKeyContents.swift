package import FabricCore
package import FabricJSON

/// The content of an `m.room_key` to-device event: a Megolm session shared with a device.
package struct RoomKeyContent: JSONCodable, Sendable, Hashable {
    /// The encryption algorithm of the session.
    package var algorithm: EncryptionAlgorithm
    /// The room the session is for.
    package var roomId: RoomId
    /// The session ID.
    package var sessionId: MegolmSessionId
    /// The session key as unpadded Base64.
    package var sessionKey: String
    /// Whether the session may be shared with users who join later; `false` when absent.
    package var sharedHistory: Bool?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A room key.
    package init(
        algorithm: EncryptionAlgorithm, roomId: RoomId, sessionId: MegolmSessionId, sessionKey: String,
        sharedHistory: Bool? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.algorithm = algorithm
        self.roomId = roomId
        self.sessionId = sessionId
        self.sessionKey = sessionKey
        self.sharedHistory = sharedHistory
        self.extensions = extensions
    }

    /// Decodes a room key; the algorithm, room, session and key are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        algorithm = try fields.required("algorithm", as: EncryptionAlgorithm.self)
        roomId = try fields.required("room_id", as: RoomId.self)
        sessionId = try fields.required("session_id", as: MegolmSessionId.self)
        sessionKey = try fields.required("session_key", as: String.self)
        sharedHistory = fields.lenient("shared_history", as: Bool.self)
        extensions = try fields.extensions()
    }

    /// Encodes the room key.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("algorithm", algorithm)
        writer.write("room_id", roomId)
        writer.write("session_id", sessionId)
        writer.write("session_key", sessionKey)
        writer.writeIfPresent("shared_history", sharedHistory)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.forwarded_room_key` to-device event: a session forwarded by a device that was
/// not its creator.
package struct ForwardedRoomKeyContent: JSONCodable, Sendable, Hashable {
    /// The encryption algorithm of the session.
    package var algorithm: EncryptionAlgorithm
    /// The room the session is for.
    package var roomId: RoomId
    /// The Curve25519 key of the device that created the session.
    package var senderKey: String
    /// The session ID.
    package var sessionId: MegolmSessionId
    /// The session key as unpadded Base64.
    package var sessionKey: String
    /// The Ed25519 key the creator claimed.
    package var senderClaimedEd25519Key: String
    /// The Curve25519 keys of the devices the session passed through.
    package var forwardingChain: ForwardingChain?
    /// Whether the session may be shared with users who join later; `false` when absent.
    package var sharedHistory: Bool?
    /// The withheld notice that came with the session, as received.
    package var withheld: JSONValue?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A forwarded room key.
    package init(
        algorithm: EncryptionAlgorithm, roomId: RoomId, senderKey: String, sessionId: MegolmSessionId,
        sessionKey: String, senderClaimedEd25519Key: String, forwardingChain: ForwardingChain? = nil,
        sharedHistory: Bool? = nil, withheld: JSONValue? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.algorithm = algorithm
        self.roomId = roomId
        self.senderKey = senderKey
        self.sessionId = sessionId
        self.sessionKey = sessionKey
        self.senderClaimedEd25519Key = senderClaimedEd25519Key
        self.forwardingChain = forwardingChain
        self.sharedHistory = sharedHistory
        self.withheld = withheld
        self.extensions = extensions
    }

    /// Decodes a forwarded key; the session's identity and key material are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        algorithm = try fields.required("algorithm", as: EncryptionAlgorithm.self)
        roomId = try fields.required("room_id", as: RoomId.self)
        senderKey = try fields.required("sender_key", as: String.self)
        sessionId = try fields.required("session_id", as: MegolmSessionId.self)
        sessionKey = try fields.required("session_key", as: String.self)
        senderClaimedEd25519Key = try fields.required("sender_claimed_ed25519_key", as: String.self)
        forwardingChain = fields.lenient("forwarding_curve25519_key_chain", as: ForwardingChain.self)
        sharedHistory = fields.lenient("shared_history", as: Bool.self)
        withheld = fields.lenient("withheld", as: JSONValue.self)
        extensions = try fields.extensions()
    }

    /// Encodes the forwarded key.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("algorithm", algorithm)
        writer.write("room_id", roomId)
        writer.write("sender_key", senderKey)
        writer.write("session_id", sessionId)
        writer.write("session_key", sessionKey)
        writer.write("sender_claimed_ed25519_key", senderClaimedEd25519Key)
        writer.writeIfPresent("forwarding_curve25519_key_chain", forwardingChain)
        writer.writeIfPresent("shared_history", sharedHistory)
        writer.writeIfPresent("withheld", withheld)
        return writer.finish(extensions: extensions)
    }
}

/// The `forwarding_curve25519_key_chain` of a forwarded key, which some clients send as one string
/// instead of a list (matrix-rust-sdk#3247). The form is kept so the content re-encodes as received.
package enum ForwardingChain: JSONCodable, Sendable, Hashable {
    /// A list of Curve25519 keys.
    case list([String])
    /// A single key written as a string.
    case single(String)

    /// Decodes a list of strings or one string.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch json.kind {
        case .array:
            self = .list(try [String](json: json))
        case .string:
            self = .single(try json.string())
        case .null, .boolean, .number, .object:
            throw JSONDecodingError(.typeMismatch(expected: .array, found: json.kind))
        }
    }

    /// Encodes the chain in the form it was received in.
    package func jsonValue() -> JSONValue {
        switch self {
        case .list(let keys): keys.jsonValue()
        case .single(let key): .string(key)
        }
    }

    /// The keys, whichever form they arrived in.
    package var keys: [String] {
        switch self {
        case .list(let keys): keys
        case .single(let key): [key]
        }
    }
}

/// The content of an `m.room_key.withheld` to-device event: why a session was not shared.
package struct RoomKeyWithheldContent: JSONCodable, Sendable, Hashable {
    /// The encryption algorithm of the session.
    package var algorithm: EncryptionAlgorithm
    /// The room, when the notice is about one session.
    package var roomId: RoomId?
    /// The session, when the notice is about one session.
    package var sessionId: MegolmSessionId?
    /// The Curve25519 key of the sending device.
    package var senderKey: String
    /// Why the key was withheld.
    package var code: WithheldCode
    /// A human-readable reason.
    package var reason: String?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A withheld notice.
    package init(
        algorithm: EncryptionAlgorithm, roomId: RoomId? = nil, sessionId: MegolmSessionId? = nil, senderKey: String,
        code: WithheldCode, reason: String? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.algorithm = algorithm
        self.roomId = roomId
        self.sessionId = sessionId
        self.senderKey = senderKey
        self.code = code
        self.reason = reason
        self.extensions = extensions
    }

    /// Decodes a withheld notice; the algorithm, sender key and code are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        algorithm = try fields.required("algorithm", as: EncryptionAlgorithm.self)
        roomId = fields.lenient("room_id", as: RoomId.self)
        sessionId = fields.lenient("session_id", as: MegolmSessionId.self)
        senderKey = try fields.required("sender_key", as: String.self)
        code = try fields.required("code", as: WithheldCode.self)
        reason = fields.lenient("reason", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the withheld notice.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("algorithm", algorithm)
        writer.writeIfPresent("room_id", roomId)
        writer.writeIfPresent("session_id", sessionId)
        writer.write("sender_key", senderKey)
        writer.write("code", code)
        writer.writeIfPresent("reason", reason)
        return writer.finish(extensions: extensions)
    }
}

/// The `code` of a withheld notice.
package enum WithheldCode: OpenStringEnum {
    /// `m.blacklisted`.
    case blacklisted
    /// `m.unverified`.
    case unverified
    /// `m.unauthorised`.
    case unauthorised
    /// `m.unavailable`.
    case unavailable
    /// `m.no_olm`.
    case noOlm
    /// `m.history_not_shared`.
    case historyNotShared
    /// A code a later spec adds.
    case unknown(String)

    /// The known codes.
    package static var knownCases: [WithheldCode] {
        [.blacklisted, .unverified, .unauthorised, .unavailable, .noOlm, .historyNotShared]
    }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .blacklisted: "m.blacklisted"
        case .unverified: "m.unverified"
        case .unauthorised: "m.unauthorised"
        case .unavailable: "m.unavailable"
        case .noOlm: "m.no_olm"
        case .historyNotShared: "m.history_not_shared"
        case .unknown(let value): value
        }
    }
}
