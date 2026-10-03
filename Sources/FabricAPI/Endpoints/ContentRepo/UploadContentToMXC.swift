package import FabricCore
package import FabricJSON

/// Upload content to an mxc:// URI that was created earlier.
///
/// `PUT /_matrix/media/v3/upload/{serverName}/{mediaId}`
///
/// Added in Matrix v1.7.
package struct UploadContentToMXC: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.uploadContentToMXC
    /// The HTTP method.
    package static let method = HTTPMethod.put
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.mediaUpload
    /// The prefix family of the path.
    package static let base = APIBase.mediaV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/upload/{serverName}/{mediaId}"

    /// The server name from the mxc:// URI (the authority component).
    package let serverName: ServerName

    /// The media ID from the mxc:// URI (the path component).
    package let mediaId: String

    /// The name of the file being uploaded
    package let filename: String?

    /// The staged file streamed as the request body with a known Content-Length.
    package let file: StagedFile

    /// Creates the request; a missing required parameter does not compile.
    package init(
        serverName: ServerName,
        mediaId: String,
        filename: String? = nil,
        file: StagedFile
    ) {
        self.serverName = serverName
        self.mediaId = mediaId
        self.filename = filename
        self.file = file
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("upload"),
                .parameter(serverName.rawValue),
                .parameter(mediaId),
            ])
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
