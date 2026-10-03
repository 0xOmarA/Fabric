package import FabricCore
package import FabricJSON

/// A device's identity: the `device_keys` object of `/keys/upload` and `/keys/query`
/// (spec `device_keys.yaml`, EI 1.4).
///
/// Everything that identifies the device and carries its signature is strict, because a device record
/// with a missing key or signature must never be trusted. `unsigned` is lenient. The exact bytes are kept
/// when the object was received, and `signedBytes()` canonicalises those, not this model, so a member
/// added by a newer client stays covered by its signature.
package struct DeviceKeysObject: JSONCodable, Sendable, Hashable {
    /// The owner.
    package var userId: UserId
    /// The device.
    package var deviceId: DeviceId
    /// The encryption algorithms the device supports.
    package var algorithms: [EncryptionAlgorithm]
    /// The device's public keys by `algorithm:device_id`.
    package var keys: KeyMap
    /// The signatures over the object.
    package var signatures: Signatures
    /// Unsigned data such as the display name, when given and well formed.
    package var unsigned: DeviceKeysUnsigned?
    /// The bytes the object was received as; `nil` for an object Fabric built.
    package var received: RawJSON?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A device-keys object Fabric builds.
    package init(
        userId: UserId, deviceId: DeviceId, algorithms: [EncryptionAlgorithm], keys: KeyMap, signatures: Signatures,
        unsigned: DeviceKeysUnsigned? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.deviceId = deviceId
        self.algorithms = algorithms
        self.keys = keys
        self.signatures = signatures
        self.unsigned = unsigned
        received = nil
        self.extensions = extensions
    }

    /// Decodes a received device-keys object.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        userId = try fields.required("user_id", as: UserId.self)
        deviceId = try fields.required("device_id", as: DeviceId.self)
        algorithms = try fields.required("algorithms", as: [EncryptionAlgorithm].self)
        keys = try fields.required("keys", as: KeyMap.self)
        signatures = try fields.required("signatures", as: Signatures.self)
        unsigned = fields.lenient("unsigned", as: DeviceKeysUnsigned.self)
        received = fields.raw
        extensions = try fields.extensions()
    }

    /// Encodes the object from its fields; use `received` when the original bytes matter.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("user_id", userId)
        writer.write("device_id", deviceId)
        writer.write("algorithms", algorithms)
        writer.write("keys", keys)
        writer.write("signatures", signatures)
        writer.writeIfPresent("unsigned", unsigned)
        return writer.finish(extensions: extensions)
    }

    /// The canonical bytes the object's signatures cover.
    package func signedBytes() throws(SignedPayloadError) -> [UInt8] {
        try SignedPayload.canonicalBytes(received: received, built: jsonValue())
    }

    /// The device's Ed25519 key, the one named `ed25519:<device_id>`.
    package var ed25519Key: String? {
        keys[KeyID(algorithm: .ed25519, identifier: deviceId.rawValue)]
    }

    /// The device's Curve25519 identity key, the one named `curve25519:<device_id>`.
    package var curve25519Key: String? {
        keys[KeyID(algorithm: .curve25519, identifier: deviceId.rawValue)]
    }
}

/// The `unsigned` object of a device-keys object.
package struct DeviceKeysUnsigned: JSONCodable, Sendable, Hashable {
    /// The name the user gave the device, when the server shares it.
    package var deviceDisplayName: String?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An unsigned object.
    package init(deviceDisplayName: String? = nil, extensions: JSONObject = JSONObject()) {
        self.deviceDisplayName = deviceDisplayName
        self.extensions = extensions
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        deviceDisplayName = fields.lenient("device_display_name", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("device_display_name", deviceDisplayName)
        return writer.finish(extensions: extensions)
    }
}

/// A signed one-time or fallback key (spec `one_time_keys.yaml`, EI 1.4).
package struct SignedKeyObject: JSONCodable, Sendable, Hashable {
    /// The Curve25519 public key as unpadded Base64.
    package var key: String
    /// The signatures over the object.
    package var signatures: Signatures
    /// Whether this is a fallback key; `false` when absent.
    package var fallback: Bool?
    /// The bytes the object was received as; `nil` for an object Fabric built.
    package var received: RawJSON?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A signed key Fabric builds.
    package init(key: String, signatures: Signatures, fallback: Bool? = nil, extensions: JSONObject = JSONObject()) {
        self.key = key
        self.signatures = signatures
        self.fallback = fallback
        received = nil
        self.extensions = extensions
    }

    /// Decodes a received signed key.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        key = try fields.required("key", as: String.self)
        signatures = try fields.required("signatures", as: Signatures.self)
        fallback = fields.lenient("fallback", as: Bool.self)
        received = fields.raw
        extensions = try fields.extensions()
    }

    /// Encodes the object from its fields; use `received` when the original bytes matter.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("key", key)
        writer.write("signatures", signatures)
        writer.writeIfPresent("fallback", fallback)
        return writer.finish(extensions: extensions)
    }

    /// The canonical bytes the object's signatures cover.
    package func signedBytes() throws(SignedPayloadError) -> [UInt8] {
        try SignedPayload.canonicalBytes(received: received, built: jsonValue())
    }

    /// Whether this is a fallback key.
    package var isFallback: Bool {
        fallback ?? false
    }
}

/// One value of a `/keys/claim` result or a `one_time_keys` map: a signed key object, or a bare key for
/// an algorithm without signatures.
package enum ClaimedKey: JSONCodable, Sendable, Hashable {
    /// A bare Curve25519 key.
    case unsigned(String)
    /// A signed key object.
    case signed(SignedKeyObject)

    /// Decodes a string or a signed key object.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch json.kind {
        case .string:
            self = .unsigned(try json.string())
        case .object:
            self = .signed(try SignedKeyObject(json: json))
        case .null, .boolean, .number, .array:
            throw JSONDecodingError(.typeMismatch(expected: .object, found: json.kind))
        }
    }

    /// Encodes the value.
    package func jsonValue() -> JSONValue {
        switch self {
        case .unsigned(let key): .string(key)
        case .signed(let object): object.jsonValue()
        }
    }
}

/// A cross-signing key: master, self-signing or user-signing (spec `cross_signing_key.yaml`).
package struct CrossSigningKeyObject: JSONCodable, Sendable, Hashable {
    /// The owner.
    package var userId: UserId
    /// What the key is for.
    package var usage: [CrossSigningUsage]
    /// The public key by `ed25519:<public key>`.
    package var keys: KeyMap
    /// The signatures over the object; absent on a master key nobody signed.
    package var signatures: Signatures?
    /// The bytes the object was received as; `nil` for an object Fabric built.
    package var received: RawJSON?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A cross-signing key Fabric builds.
    package init(
        userId: UserId, usage: [CrossSigningUsage], keys: KeyMap, signatures: Signatures? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.usage = usage
        self.keys = keys
        self.signatures = signatures
        received = nil
        self.extensions = extensions
    }

    /// Decodes a received cross-signing key.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        userId = try fields.required("user_id", as: UserId.self)
        usage = try fields.required("usage", as: [CrossSigningUsage].self)
        keys = try fields.required("keys", as: KeyMap.self)
        signatures = fields.lenient("signatures", as: Signatures.self)
        received = fields.raw
        extensions = try fields.extensions()
    }

    /// Encodes the object from its fields; use `received` when the original bytes matter.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("user_id", userId)
        writer.write("usage", usage)
        writer.write("keys", keys)
        writer.writeIfPresent("signatures", signatures)
        return writer.finish(extensions: extensions)
    }

    /// The canonical bytes the object's signatures cover.
    package func signedBytes() throws(SignedPayloadError) -> [UInt8] {
        try SignedPayload.canonicalBytes(received: received, built: jsonValue())
    }
}

/// A `usage` of a cross-signing key.
package enum CrossSigningUsage: OpenStringEnum {
    /// `master`.
    case master
    /// `self_signing`.
    case selfSigning
    /// `user_signing`.
    case userSigning
    /// A usage a later spec adds.
    case unknown(String)

    /// The known usages.
    package static var knownCases: [CrossSigningUsage] { [.master, .selfSigning, .userSigning] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .master: "master"
        case .selfSigning: "self_signing"
        case .userSigning: "user_signing"
        case .unknown(let value): value
        }
    }
}
