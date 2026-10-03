package import FabricJSON

/// Get information about a URL for a client
///
/// `GET /_matrix/client/v1/media/preview_url`
///
/// Added in Matrix v1.11.
package struct GetUrlPreviewAuthed: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetUrlPreviewAuthedResponse
    /// The operation.
    package static let operation = OperationID.getUrlPreviewAuthed
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.mediaDownload
    /// The prefix family of the path.
    package static let base = APIBase.clientV1
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/media/preview_url"

    /// The URL to get a preview of.
    package let url: String

    /// The preferred point in time to return a preview for. The server may return a newer version if it does
    /// not have the requested version available.
    package let ts: Int64?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        url: String,
        ts: Int64? = nil
    ) {
        self.url = url
        self.ts = ts
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("media"), .literal("preview_url")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            QueryItem(name: "url", value: url),
            ts.map { QueryItem(name: "ts", value: String($0)) }
        ] as [QueryItem?]).compactMap(\.self)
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

/// A JSON object defined by the specification (GetUrlPreviewAuthedResponse).
package struct GetUrlPreviewAuthedResponse: JSONCodable, Equatable {
    /// The byte-size of the image. Omitted if there is no image attached.
    package let matrixImageSize: Int64?

    /// An mxc:// URI to the image. Omitted if there is no image.
    package let ogImage: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        matrixImageSize: Int64? = nil,
        ogImage: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.matrixImageSize = matrixImageSize
        self.ogImage = ogImage
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        matrixImageSize = try json.decodeOptional(Int64.self, at: "matrix:image:size")
        ogImage = try json.decodeOptional(String.self, at: "og:image")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                matrixImageSize.map { JSONObject.Member(key: "matrix:image:size", value: $0.jsonValue()) },
                ogImage.map { JSONObject.Member(key: "og:image", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["matrix:image:size", "og:image"]
}
