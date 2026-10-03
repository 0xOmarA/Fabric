package import FabricCore

/// Download content from the content repository overriding the file name
///
/// `GET /_matrix/media/v3/download/{serverName}/{mediaId}/{fileName}`
///
/// Deprecated by the specification.
package struct GetContentOverrideName: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = MediaContent
    /// The operation.
    package static let operation = OperationID.getContentOverrideName
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.none
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.mediaDownload
    /// The prefix family of the path.
    package static let base = APIBase.mediaV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/download/{serverName}/{mediaId}/{fileName}"

    /// The server name from the mxc:// URI (the authority component).
    package let serverName: ServerName

    /// The media ID from the mxc:// URI (the path component).
    package let mediaId: String

    /// A filename to give in the Content-Disposition header.
    package let fileName: String

    /// Indicates to the server that it should not attempt to fetch the media if it is deemed remote. This is
    /// to prevent routing loops where the server contacts itself.
    package let allowRemote: Bool?

    /// The maximum number of milliseconds that the client is willing to wait to start receiving data, in the
    /// case that the content has not yet been uploaded. The default value is 20000 (20 seconds). The content
    /// repository SHOULD impose a maximum value for this parameter. The content repository MAY respond before
    /// the timeout.
    package let serverTimeout: Duration?

    /// Indicates to the server that it may return a 307 or 308 redirect response that points at the relevant
    /// media content. When not explicitly set to true the server must return the media content itself.
    package let allowRedirect: Bool?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        serverName: ServerName,
        mediaId: String,
        fileName: String,
        allowRemote: Bool? = nil,
        serverTimeout: Duration? = nil,
        allowRedirect: Bool? = nil
    ) {
        self.serverName = serverName
        self.mediaId = mediaId
        self.fileName = fileName
        self.allowRemote = allowRemote
        self.serverTimeout = serverTimeout
        self.allowRedirect = allowRedirect
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("download"),
                .parameter(serverName.rawValue),
                .parameter(mediaId),
                .parameter(fileName),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            allowRemote.map { QueryItem(name: "allow_remote", value: $0 ? "true" : "false") },
            serverTimeout.map { QueryItem(name: "timeout_ms", value: String($0.wholeMilliseconds)) },
            allowRedirect.map { QueryItem(name: "allow_redirect", value: $0 ? "true" : "false") }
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
