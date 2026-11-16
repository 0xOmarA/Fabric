internal import FabricCore
package import FabricJSON

/// The content of an `m.secret_storage.key.<key id>` account-data event: how a secret-storage key was
/// made (spec `secrets.md`, EI 1.4).
package struct SecretStorageKeyDescription: JSONCodable, Sendable, Hashable {
    /// The algorithm the key is used with.
    package var algorithm: SecretStorageAlgorithm
    /// A human-readable name.
    package var name: String?
    /// How the key derives from a passphrase, when it does.
    package var passphrase: SecretStoragePassphrase?
    /// The IV of the key check, when given.
    package var iv: String?
    /// The MAC of the key check, when given.
    package var mac: String?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A key description.
    package init(
        algorithm: SecretStorageAlgorithm, name: String? = nil, passphrase: SecretStoragePassphrase? = nil,
        iv: String? = nil, mac: String? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.algorithm = algorithm
        self.name = name
        self.passphrase = passphrase
        self.iv = iv
        self.mac = mac
        self.extensions = extensions
    }

    /// Decodes a key description; `algorithm` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        algorithm = try fields.required("algorithm", as: SecretStorageAlgorithm.self)
        name = fields.lenient("name", as: String.self)
        passphrase = fields.lenient("passphrase", as: SecretStoragePassphrase.self)
        iv = fields.lenient("iv", as: String.self)
        mac = fields.lenient("mac", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the key description.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("algorithm", algorithm)
        writer.writeIfPresent("name", name)
        writer.writeIfPresent("passphrase", passphrase)
        writer.writeIfPresent("iv", iv)
        writer.writeIfPresent("mac", mac)
        return writer.finish(extensions: extensions)
    }
}

/// The `passphrase` object of a key description: the PBKDF2 parameters.
package struct SecretStoragePassphrase: JSONCodable, Sendable, Hashable {
    /// The derivation algorithm.
    package var algorithm: PassphraseAlgorithm
    /// The PBKDF2 salt.
    package var salt: String
    /// The PBKDF2 iteration count.
    package var iterations: Int64
    /// The number of bits to derive; 256 when absent.
    package var bits: Int64?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A passphrase description.
    package init(
        algorithm: PassphraseAlgorithm, salt: String, iterations: Int64, bits: Int64? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.algorithm = algorithm
        self.salt = salt
        self.iterations = iterations
        self.bits = bits
        self.extensions = extensions
    }

    /// Decodes a passphrase description; the algorithm, salt and iterations are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        algorithm = try fields.required("algorithm", as: PassphraseAlgorithm.self)
        salt = try fields.required("salt", as: String.self)
        iterations = WireNumber.count(try fields.required("iterations", as: Int64.self))
        bits = fields.lenient("bits", as: Int64.self).map(WireNumber.count)
        extensions = try fields.extensions()
    }

    /// Encodes the passphrase description.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("algorithm", algorithm)
        writer.write("salt", salt)
        writer.write("iterations", iterations)
        writer.writeIfPresent("bits", bits)
        return writer.finish(extensions: extensions)
    }

    /// The number of bits to derive, with the spec's default of 256.
    package var effectiveBits: Int64 {
        bits ?? 256
    }
}

/// The content of an `m.secret_storage.default_key` account-data event.
package struct DefaultKeyContent: JSONCodable, Sendable, Hashable {
    /// The ID of the default key.
    package var key: String
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A default-key pointer.
    package init(key: String, extensions: JSONObject = JSONObject()) {
        self.key = key
        self.extensions = extensions
    }

    /// Decodes the pointer; `key` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        key = try fields.required("key", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the pointer.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("key", key)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an account-data event that holds a secret, such as `m.cross_signing.master`: the secret
/// encrypted under each key that can open it.
package struct EncryptedSecretContent: JSONCodable, Sendable, Hashable {
    /// The encrypted copies in order.
    package var encrypted: [EncryptedSecret]
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An encrypted secret.
    package init(encrypted: [EncryptedSecret], extensions: JSONObject = JSONObject()) {
        self.encrypted = encrypted
        self.extensions = extensions
    }

    /// Decodes an encrypted secret; `encrypted` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        guard let view = fields.member("encrypted") else {
            throw JSONDecodingError(.missingKey("encrypted"))
        }
        var copies: [EncryptedSecret] = []
        for member in try view.members() {
            do {
                copies.append(try EncryptedSecret(keyId: member.key.rawValue, json: member.value))
            } catch {
                throw error.prefixed(with: .key(member.key)).prefixed(with: .key("encrypted"))
            }
        }
        encrypted = copies
        fields.take("encrypted")
        extensions = try fields.extensions()
    }

    /// Encodes the encrypted secret.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        let members = encrypted.map { JSONObject.Member(key: JSONKey($0.keyId), value: $0.jsonValue()) }
        writer.write("encrypted", JSONValue.object(JSONObject(members: members)))
        return writer.finish(extensions: extensions)
    }
}

/// A secret encrypted under one key, in the `m.secret_storage.v1.aes-hmac-sha2` format.
package struct EncryptedSecret: Sendable, Hashable {
    /// The ID of the key it is encrypted under.
    package var keyId: String
    /// The AES IV as Base64.
    package var iv: String
    /// The ciphertext as Base64.
    package var ciphertext: String
    /// The MAC as Base64.
    package var mac: String
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An encrypted copy.
    package init(
        keyId: String, iv: String, ciphertext: String, mac: String, extensions: JSONObject = JSONObject()
    ) {
        self.keyId = keyId
        self.iv = iv
        self.ciphertext = ciphertext
        self.mac = mac
        self.extensions = extensions
    }

    /// Decodes the object stored under `keyId`; the IV, ciphertext and MAC are required.
    package init(keyId: String, json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        self.keyId = keyId
        iv = try fields.required("iv", as: String.self)
        ciphertext = try fields.required("ciphertext", as: String.self)
        mac = try fields.required("mac", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the copy without its key ID, which is the key it is stored under.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("iv", iv)
        writer.write("ciphertext", ciphertext)
        writer.write("mac", mac)
        return writer.finish(extensions: extensions)
    }
}

/// The `algorithm` of a secret-storage key.
package enum SecretStorageAlgorithm: OpenStringEnum {
    /// `m.secret_storage.v1.aes-hmac-sha2`.
    case aesHmacSha2V1
    /// An algorithm a later spec adds.
    case unknown(String)

    /// The known algorithms.
    package static var knownCases: [SecretStorageAlgorithm] { [.aesHmacSha2V1] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .aesHmacSha2V1: "m.secret_storage.v1.aes-hmac-sha2"
        case .unknown(let value): value
        }
    }
}

/// The `algorithm` of a passphrase derivation.
package enum PassphraseAlgorithm: OpenStringEnum {
    /// `m.pbkdf2`.
    case pbkdf2
    /// An algorithm a later spec adds.
    case unknown(String)

    /// The known algorithms.
    package static var knownCases: [PassphraseAlgorithm] { [.pbkdf2] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .pbkdf2: "m.pbkdf2"
        case .unknown(let value): value
        }
    }
}

/// The name of a secret kept in secret storage or requested with `m.secret.request`.
package enum SecretName: OpenStringEnum {
    /// `m.cross_signing.master`.
    case crossSigningMaster
    /// `m.cross_signing.self_signing`.
    case crossSigningSelfSigning
    /// `m.cross_signing.user_signing`.
    case crossSigningUserSigning
    /// `m.megolm_backup.v1`.
    case megolmBackupV1
    /// A secret Fabric does not know.
    case unknown(String)

    /// The known secrets.
    package static var knownCases: [SecretName] {
        [.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning, .megolmBackupV1]
    }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .crossSigningMaster: "m.cross_signing.master"
        case .crossSigningSelfSigning: "m.cross_signing.self_signing"
        case .crossSigningUserSigning: "m.cross_signing.user_signing"
        case .megolmBackupV1: "m.megolm_backup.v1"
        case .unknown(let value): value
        }
    }
}
