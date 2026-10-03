import FabricCore
package import FabricJSON
package import FabricProtocol

/// Update information about an existing backup.
///
/// `PUT /_matrix/client/v3/room_keys/version/{version}`
///
/// Added in Matrix v1.1.
package struct PutRoomKeysVersion: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.putRoomKeysVersion
    /// The HTTP method.
    package static let method = HTTPMethod.put
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.keys
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/room_keys/version/{version}"

    /// The backup version to update, as returned in the version parameter in the response of POST
    /// /_matrix/client/v3/room_keys/version or GET /_matrix/client/v3/room_keys/version/{version}.
    package let version: BackupVersionID

    /// The JSON request body.
    package let request: PutRoomKeysVersionRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        version: BackupVersionID,
        request: PutRoomKeysVersionRequest
    ) {
        self.version = version
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("room_keys"),
                .literal("version"),
                .parameter(version.rawValue),
            ])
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

/// The JSON request body of putRoomKeysVersion.
package struct PutRoomKeysVersionRequest: JSONCodable, Equatable {
    /// The algorithm used for storing backups. Must be the same as the algorithm currently used by the
    /// backup.
    package let algorithm: PutRoomKeysVersionRequestAlgorithm

    /// Algorithm-dependent data. See the documentation for the backup algorithms in Server-side key backups
    /// for more information on the expected format of the data.
    package let authData: JSONObject

    /// The backup version. If present, must be the same as the version in the path parameter.
    package let version: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        algorithm: PutRoomKeysVersionRequestAlgorithm,
        authData: JSONObject,
        version: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.algorithm = algorithm
        self.authData = authData
        self.version = version
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        algorithm = try json.decode(PutRoomKeysVersionRequestAlgorithm.self, at: "algorithm")
        authData = try json.decode(JSONObject.self, at: "auth_data")
        version = try json.decodeOptional(String.self, at: "version")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "algorithm", value: algorithm.jsonValue()),
                JSONObject.Member(key: "auth_data", value: authData.jsonValue()),
                version.map { JSONObject.Member(key: "version", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["algorithm", "auth_data", "version"]
}

/// The algorithm used for storing backups. Must be the same as the algorithm currently used by the backup.
package enum PutRoomKeysVersionRequestAlgorithm: OpenStringEnum {
    /// `m.megolm_backup.v1.curve25519-aes-sha2`.
    case mMegolmBackupV1Curve25519AesSha2
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [PutRoomKeysVersionRequestAlgorithm] { [.mMegolmBackupV1Curve25519AesSha2] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .mMegolmBackupV1Curve25519AesSha2: "m.megolm_backup.v1.curve25519-aes-sha2"
        case .unknown(let value): value
        }
    }
}
