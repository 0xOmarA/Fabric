package import FabricCore
package import FabricJSON

/// Upload some content to the content repository.
///
/// `POST /_matrix/media/v3/upload`
package struct UploadContent: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = UploadContentResponse
    /// The operation.
    package static let operation = OperationID.uploadContent
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.mediaUpload
    /// The prefix family of the path.
    package static let base = APIBase.mediaV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/upload"

    /// The name of the file being uploaded
    package let filename: String?

    /// The staged file streamed as the request body with a known Content-Length.
    package let file: StagedFile

    /// Creates the request; a missing required parameter does not compile.
    package init(
        filename: String? = nil,
        file: StagedFile
    ) {
        self.filename = filename
        self.file = file
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("upload")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            filename.map { QueryItem(name: "filename", value: $0) }
        ] as [QueryItem?]).compactMap(\.self)
    }

    /// The request body.
    package var body: RequestBody {
        .file(file)
    }

    /// The first-byte and idle deadlines of the request.
    package var timeout: TimeoutProfile {
        .transfer
    }

    /// Decodes the success response.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}

/// A JSON object defined by the specification (UploadContentResponse).
package struct UploadContentResponse: JSONCodable, Equatable {
    /// The mxc:// URI to the uploaded content.
    package let contentUri: MxcUri

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        contentUri: MxcUri,
        extensions: JSONObject = JSONObject()
    ) {
        self.contentUri = contentUri
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        contentUri = try json.decode(MxcUri.self, at: "content_uri")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "content_uri", value: contentUri.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["content_uri"]
}
