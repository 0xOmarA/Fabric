package import FabricCore
package import FabricJSON

/// The `file` object of an encrypted attachment (spec `encrypted_file.yaml`, EI 1.4).
///
/// The fields a client needs to fetch, verify and decrypt the ciphertext are strict: without `url`,
/// `key.k`, `key.alg`, `iv`, `hashes.sha256` or `v` the attachment cannot be opened safely, so the content
/// that carries it is malformed. `kty`, `key_ops` and `ext` are lenient. Whether the version and algorithm
/// are ones Fabric accepts is checked where the file is used (`isSupported`), not here, so a newer version
/// still decodes and re-encodes verbatim.
package struct EncryptedFile: JSONCodable, Sendable, Hashable {
    /// The `mxc://` URI of the ciphertext.
    package var url: MxcUri
    /// The AES key as a JSON Web Key.
    package var key: EncryptedFileKey
    /// The initialisation vector as unpadded Base64.
    package var iv: String
    /// The digests of the ciphertext.
    package var hashes: EncryptedFileHashes
    /// The attachment format version.
    package var version: AttachmentVersion
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An encrypted-file description.
    package init(
        url: MxcUri,
        key: EncryptedFileKey,
        iv: String,
        hashes: EncryptedFileHashes,
        version: AttachmentVersion = .v2,
        extensions: JSONObject = JSONObject()
    ) {
        self.url = url
        self.key = key
        self.iv = iv
        self.hashes = hashes
        self.version = version
        self.extensions = extensions
    }

    /// Decodes an encrypted-file description.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        url = try fields.required("url", as: MxcUri.self)
        key = try fields.required("key", as: EncryptedFileKey.self)
        iv = try fields.required("iv", as: String.self)
        hashes = try fields.required("hashes", as: EncryptedFileHashes.self)
        version = try fields.required("v", as: AttachmentVersion.self)
        extensions = try fields.extensions()
    }

    /// Encodes the encrypted-file description.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("url", url)
        writer.write("key", key)
        writer.write("iv", iv)
        writer.write("hashes", hashes)
        writer.write("v", version)
        return writer.finish(extensions: extensions)
    }

    /// Whether this is a `v2` attachment under an `A256CTR` key, the only form Fabric opens (ES 1.5.6).
    package var isSupported: Bool {
        version == .v2 && key.algorithm == .a256ctr
    }
}

/// The JSON Web Key of an encrypted attachment.
package struct EncryptedFileKey: JSONCodable, Sendable, Hashable {
    /// The key type, `oct` for AES, when given.
    package var keyType: JWKKeyType?
    /// The algorithm the key is for.
    package var algorithm: JWKAlgorithm
    /// The key bytes as URL-safe unpadded Base64, held as a secret: nothing prints it.
    package var k: AttachmentKeyText
    /// The permitted operations (`encrypt`, `decrypt`), when given.
    package var keyOperations: [String]?
    /// Whether the key is extractable, when given.
    package var extractable: Bool?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A key description.
    package init(
        keyType: JWKKeyType? = .oct,
        algorithm: JWKAlgorithm = .a256ctr,
        k: AttachmentKeyText,
        keyOperations: [String]? = nil,
        extractable: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.keyType = keyType
        self.algorithm = algorithm
        self.k = k
        self.keyOperations = keyOperations
        self.extractable = extractable
        self.extensions = extensions
    }

    /// Decodes a key description.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        keyType = fields.lenient("kty", as: JWKKeyType.self)
        algorithm = try fields.required("alg", as: JWKAlgorithm.self)
        k = try fields.required("k", as: AttachmentKeyText.self)
        keyOperations = fields.lenient("key_ops", as: [String].self)
        extractable = fields.lenient("ext", as: Bool.self)
        extensions = try fields.extensions()
    }

    /// Encodes the key description.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("kty", keyType)
        writer.write("alg", algorithm)
        writer.write("k", k)
        writer.writeIfPresent("key_ops", keyOperations)
        writer.writeIfPresent("ext", extractable)
        return writer.finish(extensions: extensions)
    }
}

/// The `hashes` object of an encrypted attachment.
package struct EncryptedFileHashes: JSONCodable, Sendable, Hashable {
    /// The SHA-256 of the ciphertext as unpadded Base64.
    package var sha256: String
    /// Other digests the sender added, kept verbatim.
    package var extensions: JSONObject

    /// A hashes object.
    package init(sha256: String, extensions: JSONObject = JSONObject()) {
        self.sha256 = sha256
        self.extensions = extensions
    }

    /// Decodes a hashes object.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        sha256 = try fields.required("sha256", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the hashes object.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("sha256", sha256)
        return writer.finish(extensions: extensions)
    }
}

/// The version of the encrypted-attachment format.
package enum AttachmentVersion: OpenStringEnum {
    /// Version 2, the only one the spec defines.
    case v2
    /// A version a later spec adds.
    case unknown(String)

    /// The known versions.
    package static var knownCases: [AttachmentVersion] { [.v2] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .v2: "v2"
        case .unknown(let value): value
        }
    }
}

/// The `kty` of an attachment key.
package enum JWKKeyType: OpenStringEnum {
    /// A symmetric octet-sequence key.
    case oct
    /// A key type Fabric does not know.
    case unknown(String)

    /// The known key types.
    package static var knownCases: [JWKKeyType] { [.oct] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .oct: "oct"
        case .unknown(let value): value
        }
    }
}

/// The `alg` of an attachment key.
package enum JWKAlgorithm: OpenStringEnum {
    /// AES-256 in counter mode, the only algorithm the spec defines.
    case a256ctr
    /// An algorithm Fabric does not know.
    case unknown(String)

    /// The known algorithms.
    package static var knownCases: [JWKAlgorithm] { [.a256ctr] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .a256ctr: "A256CTR"
        case .unknown(let value): value
        }
    }
}
