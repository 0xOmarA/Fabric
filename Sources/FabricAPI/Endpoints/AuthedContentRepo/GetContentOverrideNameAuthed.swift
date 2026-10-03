package import FabricCore

/// Download content from the content repository overriding the file name.
///
/// `GET /_matrix/client/v1/media/download/{serverName}/{mediaId}/{fileName}`
///
/// Added in Matrix v1.11.
package struct GetContentOverrideNameAuthed: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = MediaContent
    /// The operation.
    package static let operation = OperationID.getContentOverrideNameAuthed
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
    package static let pathTemplate = "/media/download/{serverName}/{mediaId}/{fileName}"

    /// The server name from the mxc:// URI (the authority component).
    package let serverName: ServerName

    /// The media ID from the mxc:// URI (the path component).
    package let mediaId: String

    /// A filename to give in the Content-Disposition header.
    package let fileName: String

    /// The maximum number of milliseconds that the client is willing to wait to start receiving data, in the
    /// case that the content has not yet been uploaded. The default value is 20000 (20 seconds). The content
    /// repository SHOULD impose a maximum value for this parameter. The content repository MAY respond before
    /// the timeout.
    package let serverTimeout: Duration?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        serverName: ServerName,
        mediaId: String,
        fileName: String,
        serverTimeout: Duration? = nil
    ) {
        self.serverName = serverName
        self.mediaId = mediaId
        self.fileName = fileName
        self.serverTimeout = serverTimeout
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("media"),
                .literal("download"),
                .parameter(serverName.rawValue),
                .parameter(mediaId),
                .parameter(fileName),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            serverTimeout.map { QueryItem(name: "timeout_ms", value: String($0.wholeMilliseconds)) }
        ] as [QueryItem?]).compactMap(\.self)
    }

    /// The request body.
    package var body: RequestBody {
        .none
    }

    /// The first-byte and idle deadlines of the request.
    package var timeout: TimeoutProfile {
        .transfer
    }

    /// Decodes the success response.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        MediaContent(response: response)
    }
}
