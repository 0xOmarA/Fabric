import FabricCore
package import FabricJSON
package import FabricProtocol

/// Get information about the latest backup version.
///
/// `GET /_matrix/client/v3/room_keys/version`
///
/// Added in Matrix v1.1.
package struct GetRoomKeysVersionCurrent: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetRoomKeysVersionCurrentResponse
    /// The operation.
    package static let operation = OperationID.getRoomKeysVersionCurrent
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.keys
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/room_keys/version"

    /// Creates the request; a missing required parameter does not compile.
    package init() {}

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
        .none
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

/// The 200 response of getRoomKeysVersionCurrent.
package struct GetRoomKeysVersionCurrentResponse: JSONCodable, Equatable {
    /// The algorithm used for storing backups.
    package let algorithm: GetRoomKeysVersionCurrentResponseAlgorithm

    /// Algorithm-dependent data. See the documentation for the backup algorithms in Server-side key backups
    /// for more information on the expected format of the data.
    package let authData: JSONObject

    /// The number of keys stored in the backup.
    package let count: Int64

    /// An opaque string representing stored keys in the backup. Clients can compare it with the etag value
    /// they received in the request of their last key storage request. If not equal, another client has
    /// modified the backup.
    package let etag: String

    /// The backup version.
    package let version: BackupVersionID

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        algorithm: GetRoomKeysVersionCurrentResponseAlgorithm,
        authData: JSONObject,
        count: Int64,
        etag: String,
        version: BackupVersionID,
        extensions: JSONObject = JSONObject()
    ) {
        self.algorithm = algorithm
        self.authData = authData
        self.count = count
        self.etag = etag
        self.version = version
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        algorithm = try json.decode(GetRoomKeysVersionCurrentResponseAlgorithm.self, at: "algorithm")
        authData = try json.decode(JSONObject.self, at: "auth_data")
        count = try json.decode(Int64.self, at: "count")
        etag = try json.decode(String.self, at: "etag")
        version = try json.decode(BackupVersionID.self, at: "version")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "algorithm", value: algorithm.jsonValue()),
                JSONObject.Member(key: "auth_data", value: authData.jsonValue()),
                JSONObject.Member(key: "count", value: count.jsonValue()),
                JSONObject.Member(key: "etag", value: etag.jsonValue()),
                JSONObject.Member(key: "version", value: version.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["algorithm", "auth_data", "count", "etag", "version"]
}

/// The algorithm used for storing backups.
package enum GetRoomKeysVersionCurrentResponseAlgorithm: OpenStringEnum {
    /// `m.megolm_backup.v1.curve25519-aes-sha2`.
    case mMegolmBackupV1Curve25519AesSha2
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetRoomKeysVersionCurrentResponseAlgorithm] { [.mMegolmBackupV1Curve25519AesSha2] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .mMegolmBackupV1Curve25519AesSha2: "m.megolm_backup.v1.curve25519-aes-sha2"
        case .unknown(let value): value
        }
    }
}
