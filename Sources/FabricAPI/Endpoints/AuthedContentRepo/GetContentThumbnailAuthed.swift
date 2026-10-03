package import FabricCore
package import FabricProtocol

/// Download a thumbnail of content from the content repository
///
/// `GET /_matrix/client/v1/media/thumbnail/{serverName}/{mediaId}`
///
/// Added in Matrix v1.11.
package struct GetContentThumbnailAuthed: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = MediaContent
    /// The operation.
    package static let operation = OperationID.getContentThumbnailAuthed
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
    package static let pathTemplate = "/media/thumbnail/{serverName}/{mediaId}"

    /// The server name from the mxc:// URI (the authority component).
    package let serverName: ServerName

    /// The media ID from the mxc:// URI (the path component).
    package let mediaId: String

    /// The *desired* width of the thumbnail. The actual thumbnail may be larger than the size specified.
    package let width: Int64

    /// The *desired* height of the thumbnail. The actual thumbnail may be larger than the size specified.
    package let height: Int64

    /// The desired resizing method. See the Thumbnails section for more information.
    package let methodParameter: GetContentThumbnailAuthedMethod?

    /// The maximum number of milliseconds that the client is willing to wait to start receiving data, in the
    /// case that the content has not yet been uploaded. The default value is 20000 (20 seconds). The content
    /// repository SHOULD impose a maximum value for this parameter. The content repository MAY respond before
    /// the timeout.
    package let serverTimeout: Duration?

    /// Indicates preference for an animated thumbnail from the server, if possible. Animated thumbnails
    /// typically use the content types image/gif, image/png (with APNG format), image/apng, and image/webp
    /// instead of the common static image/png or image/jpeg content types.
    package let animated: Bool?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        serverName: ServerName,
        mediaId: String,
        width: Int64,
        height: Int64,
        methodParameter: GetContentThumbnailAuthedMethod? = nil,
        serverTimeout: Duration? = nil,
        animated: Bool? = nil
    ) {
        self.serverName = serverName
        self.mediaId = mediaId
        self.width = width
        self.height = height
        self.methodParameter = methodParameter
        self.serverTimeout = serverTimeout
        self.animated = animated
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("media"),
                .literal("thumbnail"),
                .parameter(serverName.rawValue),
                .parameter(mediaId),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            QueryItem(name: "width", value: String(width)),
            QueryItem(name: "height", value: String(height)),
            methodParameter.map { QueryItem(name: "method", value: $0.wireValue) },
            serverTimeout.map { QueryItem(name: "timeout_ms", value: String($0.wholeMilliseconds)) },
            animated.map { QueryItem(name: "animated", value: $0 ? "true" : "false") }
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

/// The values of the GetContentThumbnailAuthedMethod field; other values are kept verbatim.
package enum GetContentThumbnailAuthedMethod: OpenStringEnum {
    /// `crop`.
    case crop
    /// `scale`.
    case scale
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetContentThumbnailAuthedMethod] { [.crop, .scale] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .crop: "crop"
        case .scale: "scale"
        case .unknown(let value): value
        }
    }
}
