import FabricCore
package import FabricJSON

/// Delete an existing key backup.
///
/// `DELETE /_matrix/client/v3/room_keys/version/{version}`
///
/// Added in Matrix v1.1.
package struct DeleteRoomKeysVersion: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.deleteRoomKeysVersion
    /// The HTTP method.
    package static let method = HTTPMethod.delete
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

    /// The backup version to delete, as returned in the version parameter in the response of POST
    /// /_matrix/client/v3/room_keys/version or GET /_matrix/client/v3/room_keys/version/{version}.
    package let version: BackupVersionID

    /// Creates the request; a missing required parameter does not compile.
    package init(
        version: BackupVersionID
    ) {
        self.version = version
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
