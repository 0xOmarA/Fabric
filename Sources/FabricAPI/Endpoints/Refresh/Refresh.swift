package import FabricCore
package import FabricJSON

/// Refresh an access token
///
/// `POST /_matrix/client/v3/refresh`
///
/// Added in Matrix v1.3.
package struct Refresh: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = RefreshResponse
    /// The operation.
    package static let operation = OperationID.refresh
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.none
    /// What repeating the request does on the server.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.authentication
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/refresh"

    /// The JSON request body.
    package let request: RefreshRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: RefreshRequest
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("refresh")])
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

/// A JSON object defined by the specification (RefreshRequest).
package struct RefreshRequest: JSONCodable, Equatable {
    /// The refresh token
    package let refreshToken: RefreshToken

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        refreshToken: RefreshToken,
        extensions: JSONObject = JSONObject()
    ) {
        self.refreshToken = refreshToken
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        refreshToken = try json.decode(RefreshToken.self, at: "refresh_token")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "refresh_token", value: refreshToken.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["refresh_token"]
}

/// A JSON object defined by the specification (RefreshResponse).
package struct RefreshResponse: JSONCodable, Equatable {
    /// The new access token to use.
    package let accessToken: AccessToken

    /// The new refresh token to use when the access token needs to be refreshed again. If not given, the old
    /// refresh token can be re-used.
    package let refreshToken: RefreshToken?

    /// The lifetime of the access token, in milliseconds. If not given, the client can assume that the access
    /// token will not expire.
    package let expiresInMs: Int64?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        accessToken: AccessToken,
        refreshToken: RefreshToken? = nil,
        expiresInMs: Int64? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresInMs = expiresInMs
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        accessToken = try json.decode(AccessToken.self, at: "access_token")
        refreshToken = try json.decodeOptional(RefreshToken.self, at: "refresh_token")
        expiresInMs = try json.decodeOptional(Int64.self, at: "expires_in_ms")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "access_token", value: accessToken.jsonValue()),
                refreshToken.map { JSONObject.Member(key: "refresh_token", value: $0.jsonValue()) },
                expiresInMs.map { JSONObject.Member(key: "expires_in_ms", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["access_token", "refresh_token", "expires_in_ms"]
}
