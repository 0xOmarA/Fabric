package import FabricJSON
package import FabricProtocol

/// Create a new backup.
///
/// `POST /_matrix/client/v3/room_keys/version`
///
/// Added in Matrix v1.1.
package struct PostRoomKeysVersion: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = PostRoomKeysVersionResponse
    /// The operation.
    package static let operation = OperationID.postRoomKeysVersion
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.keys
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/room_keys/version"

    /// The JSON request body.
    package let request: PostRoomKeysVersionRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: PostRoomKeysVersionRequest
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("room_keys"), .literal("version")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
    }

    /// The request body.
    package var body: RequestBody {
        .json(EncodedJSON(request.jsonValue()))
    }

    /// The first-byte and idle deadlines of the request.
    package var timeout: TimeoutProfile {
        .standard
    }

    /// Decodes the success response.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}

/// A JSON object defined by the specification (PostRoomKeysVersionRequest).
package struct PostRoomKeysVersionRequest: JSONCodable, Equatable {
    /// The algorithm used for storing backups.
    package let algorithm: PostRoomKeysVersionRequestAlgorithm

    /// Algorithm-dependent data. See the documentation for the backup algorithms in Server-side key backups
    /// for more information on the expected format of the data.
    package let authData: JSONObject

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        algorithm: PostRoomKeysVersionRequestAlgorithm,
        authData: JSONObject,
        extensions: JSONObject = JSONObject()
    ) {
        self.algorithm = algorithm
        self.authData = authData
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        algorithm = try json.decode(PostRoomKeysVersionRequestAlgorithm.self, at: "algorithm")
        authData = try json.decode(JSONObject.self, at: "auth_data")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "algorithm", value: algorithm.jsonValue()),
                JSONObject.Member(key: "auth_data", value: authData.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["algorithm", "auth_data"]
}

/// A JSON object defined by the specification (PostRoomKeysVersionResponse).
package struct PostRoomKeysVersionResponse: JSONCodable, Equatable {
    /// The backup version. This is an opaque string.
    package let version: String

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        version: String,
        extensions: JSONObject = JSONObject()
    ) {
        self.version = version
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        version = try json.decode(String.self, at: "version")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "version", value: version.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["version"]
}

/// The algorithm used for storing backups.
package enum PostRoomKeysVersionRequestAlgorithm: OpenStringEnum {
    /// `m.megolm_backup.v1.curve25519-aes-sha2`.
    case mMegolmBackupV1Curve25519AesSha2
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [PostRoomKeysVersionRequestAlgorithm] { [.mMegolmBackupV1Curve25519AesSha2] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .mMegolmBackupV1Curve25519AesSha2: "m.megolm_backup.v1.curve25519-aes-sha2"
        case .unknown(let value): value
        }
    }
}
