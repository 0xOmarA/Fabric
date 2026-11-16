package import FabricCore
package import FabricJSON

/// The `auth_data` of a key backup version (spec `key_backup_auth_data.yaml`).
///
/// It is signed, so the received bytes are kept and `signedBytes()` canonicalises them: members a newer
/// client added stay covered.
package struct BackupAuthData: JSONCodable, Sendable, Hashable {
    /// The Curve25519 public key sessions are encrypted to, as unpadded Base64.
    package var publicKey: String
    /// The signatures over the object.
    package var signatures: Signatures?
    /// The bytes the object was received as; `nil` for an object Fabric built.
    package var received: RawJSON?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// Auth data Fabric builds.
    package init(publicKey: String, signatures: Signatures? = nil, extensions: JSONObject = JSONObject()) {
        self.publicKey = publicKey
        self.signatures = signatures
        received = nil
        self.extensions = extensions
    }

    /// Decodes received auth data; `public_key` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        publicKey = try fields.required("public_key", as: String.self)
        signatures = fields.lenient("signatures", as: Signatures.self)
        received = fields.raw
        extensions = try fields.extensions()
    }

    /// Encodes the auth data from its fields; use `received` when the original bytes matter.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("public_key", publicKey)
        writer.writeIfPresent("signatures", signatures)
        return writer.finish(extensions: extensions)
    }

    /// The canonical bytes the object's signatures cover.
    package func signedBytes() throws(SignedPayloadError) -> [UInt8] {
        try SignedPayload.canonicalBytes(received: received, built: jsonValue())
    }
}

/// The plaintext of one backed-up session (spec `key_backup_session_data.yaml`).
package struct BackupSessionData: JSONCodable, Sendable, Hashable {
    /// The encryption algorithm of the session.
    package var algorithm: EncryptionAlgorithm
    /// The Curve25519 keys of the devices the session was forwarded through.
    package var forwardingChain: ForwardingChain?
    /// The Curve25519 key of the session's creator.
    package var senderKey: String
    /// The signing keys the creator claimed; some clients omit them (matrix-rust-sdk#3211).
    package var senderClaimedKeys: AlgorithmKeyMap?
    /// The session key as unpadded Base64.
    package var sessionKey: String
    /// Whether the session may be shared with users who join later; `false` when absent.
    package var sharedHistory: Bool?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// Session data.
    package init(
        algorithm: EncryptionAlgorithm, forwardingChain: ForwardingChain? = nil, senderKey: String,
        senderClaimedKeys: AlgorithmKeyMap? = nil, sessionKey: String, sharedHistory: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.algorithm = algorithm
        self.forwardingChain = forwardingChain
        self.senderKey = senderKey
        self.senderClaimedKeys = senderClaimedKeys
        self.sessionKey = sessionKey
        self.sharedHistory = sharedHistory
        self.extensions = extensions
    }

    /// Decodes session data; the algorithm, sender key and session key are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        algorithm = try fields.required("algorithm", as: EncryptionAlgorithm.self)
        forwardingChain = fields.lenient("forwarding_curve25519_key_chain", as: ForwardingChain.self)
        senderKey = try fields.required("sender_key", as: String.self)
        senderClaimedKeys = fields.lenient("sender_claimed_keys", as: AlgorithmKeyMap.self)
        sessionKey = try fields.required("session_key", as: String.self)
        sharedHistory = fields.lenient("shared_history", as: Bool.self)
        extensions = try fields.extensions()
    }

    /// Encodes the session data.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("algorithm", algorithm)
        writer.writeIfPresent("forwarding_curve25519_key_chain", forwardingChain)
        writer.write("sender_key", senderKey)
        writer.writeIfPresent("sender_claimed_keys", senderClaimedKeys)
        writer.write("session_key", sessionKey)
        writer.writeIfPresent("shared_history", sharedHistory)
        return writer.finish(extensions: extensions)
    }
}

/// One session of a key export file: session data with the session's identity (spec
/// `megolm_export_session_data.yaml`).
package struct ExportedSessionData: JSONCodable, Sendable, Hashable {
    /// The session data.
    package var session: BackupSessionData
    /// The room the session is for.
    package var roomId: RoomId
    /// The session ID.
    package var sessionId: MegolmSessionId

    /// An exported session.
    package init(session: BackupSessionData, roomId: RoomId, sessionId: MegolmSessionId) {
        self.session = session
        self.roomId = roomId
        self.sessionId = sessionId
    }

    /// Decodes an exported session; the room and session ID are required next to the session data.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        roomId = try fields.required("room_id", as: RoomId.self)
        sessionId = try fields.required("session_id", as: MegolmSessionId.self)
        session = try BackupSessionData(json: json)
        session.extensions = JSONObject(
            members: session.extensions.members.filter { $0.key != "room_id" && $0.key != "session_id" })
    }

    /// Encodes the exported session.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("room_id", roomId)
        writer.write("session_id", sessionId)
        guard case .object(let object) = session.jsonValue() else {
            return writer.finish(extensions: JSONObject())
        }
        return writer.finish(extensions: object)
    }
}

/// The encrypted form of a backed-up session as the server stores it (`session_data` of a backup entry).
package struct BackedUpSessionData: JSONCodable, Sendable, Hashable {
    /// The ciphertext as unpadded Base64.
    package var ciphertext: String
    /// The ephemeral Curve25519 key as unpadded Base64.
    package var ephemeral: String
    /// The MAC, which some implementations send empty.
    package var mac: String
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An encrypted session.
    package init(ciphertext: String, ephemeral: String, mac: String, extensions: JSONObject = JSONObject()) {
        self.ciphertext = ciphertext
        self.ephemeral = ephemeral
        self.mac = mac
        self.extensions = extensions
    }

    /// Decodes an encrypted session; all three members are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        ciphertext = try fields.required("ciphertext", as: String.self)
        ephemeral = try fields.required("ephemeral", as: String.self)
        mac = try fields.required("mac", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the encrypted session.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("ciphertext", ciphertext)
        writer.write("ephemeral", ephemeral)
        writer.write("mac", mac)
        return writer.finish(extensions: extensions)
    }
}

/// The Fabric-defined `app.fabric.rollback_marker.<device_id>` account-data event (EI 1.8): the newest
/// crypto state a device has seen, for detecting a restored backup of the store.
package struct RollbackMarker: JSONCodable, Sendable, Hashable {
    /// The store identity the marker belongs to.
    package var storeId: String
    /// The crypto-state watermark.
    package var watermark: Int64
    /// The marker format version.
    package var version: Int64
    /// Members this type does not model, kept verbatim so a newer build's additions survive an older one.
    package var extensions: JSONObject

    /// A marker.
    package init(storeId: String, watermark: Int64, version: Int64 = 1, extensions: JSONObject = JSONObject()) {
        self.storeId = storeId
        self.watermark = watermark
        self.version = version
        self.extensions = extensions
    }

    /// Decodes a marker; all three members are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        storeId = try fields.required("store_id", as: String.self)
        watermark = WireNumber.integer(try fields.required("watermark", as: Int64.self))
        version = WireNumber.integer(try fields.required("v", as: Int64.self))
        extensions = try fields.extensions()
    }

    /// Encodes the marker.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("store_id", storeId)
        writer.write("watermark", watermark)
        writer.write("v", version)
        return writer.finish(extensions: extensions)
    }
}
