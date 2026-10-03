package import FabricCore
package import FabricJSON

/// Create a new mxc:// URI without uploading the content.
///
/// `POST /_matrix/media/v1/create`
///
/// Added in Matrix v1.7.
package struct CreateContent: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = CreateContentResponse
    /// The operation.
    package static let operation = OperationID.createContent
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.mediaUpload
    /// The prefix family of the path.
    package static let base = APIBase.mediaV1
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/create"

    /// Creates the request; a missing required parameter does not compile.
    package init() {}

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("create")])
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

/// A JSON object defined by the specification (CreateContentResponse).
package struct CreateContentResponse: JSONCodable, Equatable {
    /// The mxc:// URI at which the content will be available, once it is uploaded.
    package let contentUri: MxcUri

    /// The timestamp (in milliseconds since the unix epoch) when the generated media id will expire, if media
    /// is not uploaded.
    package let unusedExpiresAt: Int64?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        contentUri: MxcUri,
        unusedExpiresAt: Int64? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.contentUri = contentUri
        self.unusedExpiresAt = unusedExpiresAt
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        contentUri = try json.decode(MxcUri.self, at: "content_uri")
        unusedExpiresAt = try json.decodeOptional(Int64.self, at: "unused_expires_at")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "content_uri", value: contentUri.jsonValue()),
                unusedExpiresAt.map { JSONObject.Member(key: "unused_expires_at", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["content_uri", "unused_expires_at"]
}
