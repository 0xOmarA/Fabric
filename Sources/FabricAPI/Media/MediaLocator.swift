package import FabricCore
package import FabricJSON

/// The only code that turns an `mxc` URI into a request (C92). Lint rule L14 fails the build on the media
/// path prefix anywhere else, so every download, thumbnail, preview and upload of Fabric goes through here:
/// authenticated endpoints when the server advertises v1.11 or later, the legacy ones before.
package struct MediaLocator: Sendable {
    /// Which endpoint family the server serves.
    package let generation: MediaEndpointGeneration

    /// A locator for the generation derived from the persisted facts (`ServerFacts.mediaEndpointGeneration`).
    /// An unknown generation uses the authenticated endpoints; the caller retries once with `.legacy` on
    /// `unrecognized` and records the answer.
    package init(generation: MediaEndpointGeneration) {
        self.generation = generation
    }

    /// The original bytes, with an optional download file name.
    package func download(_ uri: MxcUri, name: DownloadName) -> MediaDownload {
        switch (generation, name) {
        case (.authenticated, .serverChoice), (.unknown, .serverChoice):
            MediaDownload(GetContentAuthed(serverName: uri.server, mediaId: uri.mediaId), kind: .original)
        case (.authenticated, .named(let fileName)), (.unknown, .named(let fileName)):
            MediaDownload(
                GetContentOverrideNameAuthed(serverName: uri.server, mediaId: uri.mediaId, fileName: fileName),
                kind: .original)
        case (.legacy, .serverChoice):
            MediaDownload(GetContent(serverName: uri.server, mediaId: uri.mediaId), kind: .original)
        case (.legacy, .named(let fileName)):
            MediaDownload(
                GetContentOverrideName(serverName: uri.server, mediaId: uri.mediaId, fileName: fileName), kind: .original)
        }
    }

    /// A server thumbnail in one of the spec's recommended sizes.
    package func thumbnail(_ uri: MxcUri, _ bucket: ThumbnailBucket, _ animation: ThumbnailAnimation) -> MediaDownload {
        let animated: Bool? = animation == .animatedIfAvailable ? true : nil
        switch generation {
        case .authenticated, .unknown:
            return MediaDownload(
                GetContentThumbnailAuthed(
                    serverName: uri.server, mediaId: uri.mediaId, width: bucket.width, height: bucket.height,
                    methodParameter: bucket.method == .crop ? .crop : .scale, animated: animated),
                kind: .thumbnail)
        case .legacy:
            return MediaDownload(
                GetContentThumbnail(
                    serverName: uri.server, mediaId: uri.mediaId, width: bucket.width, height: bucket.height,
                    methodParameter: bucket.method == .crop ? .crop : .scale, animated: animated),
                kind: .thumbnail)
        }
    }

    /// The picture of an identity provider of an `m.login.sso` flow (`sso_login_flow.yaml` `icon`; DESIGN 3.22.5,
    /// owner decision 16): a 32 by 32 pixel scaled thumbnail from the deprecated unauthenticated
    /// `GET /_matrix/media/v3/thumbnail`, whatever the generation, because the sign-in page has no access token yet. The
    /// schema says clients SHOULD read IdP icons there and servers SHOULD keep them out of the unauthenticated-media
    /// freeze; every version Fabric speaks (v1.1 to v1.19) has the endpoint, and the authenticated one is never asked
    /// without a token.
    package static func identityProviderIcon(_ uri: MxcUri) -> GetContentThumbnail {
        GetContentThumbnail(serverName: uri.server, mediaId: uri.mediaId, width: 32, height: 32, methodParameter: .scale)
    }

    /// A URL preview (unencrypted rooms only; policy in `PreviewPolicy`, ES 1.5.8).
    package func preview(_ url: PreviewURL) -> MediaDownload {
        switch generation {
        case .authenticated, .unknown: MediaDownload(GetUrlPreviewAuthed(url: url.text), kind: .preview)
        case .legacy: MediaDownload(GetUrlPreview(url: url.text), kind: .preview)
        }
    }

    /// `POST` that makes the server allocate a media ID for a later upload.
    package func create() -> CreateContent {
        CreateContent()
    }

    /// `PUT` of the staged bytes to the ID `create` allocated.
    package func upload(_ uri: MxcUri, _ file: StagedFile, _ name: DownloadName) -> UploadContentToMXC {
        UploadContentToMXC(serverName: uri.server, mediaId: uri.mediaId, filename: name.fileName, file: file)
    }

    /// `POST` of the staged bytes when the server does not know `create`; the server allocates the ID.
    package func uploadDirect(_ file: StagedFile, _ name: DownloadName) -> UploadContent {
        UploadContent(filename: name.fileName, file: file)
    }

    /// The original bytes of `uri` as one response read into memory through `sender`, for a reader that must never
    /// write them to a file (agent access's `AttachmentReads`, AA 9, CR-W12-53): the download endpoint of this
    /// generation, sent as a read, so the transport's single flight and negative caching apply.
    package func read(
        _ uri: MxcUri, through sender: any RequestSender, scope: RequestScope, options: ReadOptions
    ) async throws(NetworkFailure) -> MediaContent {
        switch generation {
        case .authenticated, .unknown:
            try await sender.read(GetContentAuthed(serverName: uri.server, mediaId: uri.mediaId), scope: scope, options: options).value
        case .legacy:
            try await sender.read(GetContent(serverName: uri.server, mediaId: uri.mediaId), scope: scope, options: options).value
        }
    }
}

/// The media path prefixes: the one place their text exists in `Sources/` (lint L14).
enum MediaPathPrefix {
    /// The prefix of `createContent`.
    static let v1 = "/_matrix/media/v1"
    /// The prefix of uploads and legacy reads.
    static let v3 = "/_matrix/media/v3"
}

/// The file name a download asks the server to put in `Content-Disposition`.
package enum DownloadName: Sendable, Hashable {
    /// The name the uploader gave, if any.
    case serverChoice
    /// A name chosen by the caller (a safe leaf name; FabricMedia's `SafeFileName`).
    case named(String)

    /// The name to send, or `nil` when the server chooses.
    var fileName: String? {
        switch self {
        case .serverChoice: nil
        case .named(let name): name
        }
    }
}

/// The spec's recommended thumbnail sizes; integers by construction, so a computed float can never reach
/// the API (C93), and server-side caches hit.
package enum ThumbnailBucket: Sendable, Hashable, CaseIterable {
    /// 32x32 crop (small avatars).
    case crop32
    /// 96x96 crop (avatars).
    case crop96
    /// 320x240 scale.
    case scale320x240
    /// 640x480 scale.
    case scale640x480
    /// 800x600 scale.
    case scale800x600

    /// The requested width in pixels.
    package var width: Int64 {
        switch self {
        case .crop32: 32
        case .crop96: 96
        case .scale320x240: 320
        case .scale640x480: 640
        case .scale800x600: 800
        }
    }

    /// The requested height in pixels.
    package var height: Int64 {
        switch self {
        case .crop32: 32
        case .crop96: 96
        case .scale320x240: 240
        case .scale640x480: 480
        case .scale800x600: 600
        }
    }

    /// How the server fits the image to the size.
    package var method: ThumbnailMethod {
        switch self {
        case .crop32, .crop96: .crop
        case .scale320x240, .scale640x480, .scale800x600: .scale
        }
    }
}

/// How a thumbnail is fitted to its requested size.
package enum ThumbnailMethod: Sendable, Hashable {
    /// Fill the size and cut what overflows.
    case crop
    /// Fit inside the size, keeping the aspect ratio.
    case scale
}

/// Whether to ask the server for an animated thumbnail (`animated=true`).
package enum ThumbnailAnimation: Sendable, Hashable {
    /// Static.
    case still
    /// Animated when the source is.
    case animatedIfAvailable
}

/// A page whose preview is requested: an absolute `http` or `https` URL.
package struct PreviewURL: Sendable, Hashable {
    /// The URL text.
    package let text: String

    /// Validates an absolute `http` or `https` URL.
    package init(_ text: String) throws(PreviewURLError) {
        let lowered = text.lowercased()
        guard lowered.hasPrefix("http://") || lowered.hasPrefix("https://") else {
            throw .notHTTP
        }
        guard text.utf8.count > "https://".utf8.count else {
            throw .missingHost
        }
        self.text = text
    }
}

/// Why a preview URL was refused.
package enum PreviewURLError: Error, Sendable, Hashable {
    /// The scheme is not `http` or `https`.
    case notHTTP
    /// Nothing follows the scheme.
    case missingHost
}

/// The identity of a preview for the negative cache.
package struct PreviewKey: Sendable, Hashable {
    /// The previewed page.
    package let url: PreviewURL

    /// The key of `url`.
    package init(url: PreviewURL) {
        self.url = url
    }
}

/// The identity of one fetchable representation of media for the negative cache; encrypted attachments
/// are keyed by the `mxc` URI of their ciphertext, which is what the server serves.
package struct MediaCacheKey: Sendable, Hashable {
    /// The content URI.
    package let uri: MxcUri
    /// Which representation.
    package let variant: MediaVariantKey

    /// The key of `variant` of `uri`.
    package init(uri: MxcUri, variant: MediaVariantKey) {
        self.uri = uri
        self.variant = variant
    }
}

/// The representation of a media object a key names.
package enum MediaVariantKey: Sendable, Hashable {
    /// The original bytes.
    case original
    /// A server thumbnail.
    case thumbnail(ThumbnailBucket, ThumbnailAnimation)
}

/// What a download is, for the transport and the negative cache.
package enum MediaDownloadKind: Sendable, Hashable {
    /// The original bytes of a media object.
    case original
    /// A server-generated thumbnail.
    case thumbnail
    /// A URL preview document (JSON, not bytes of a file).
    case preview
}

/// A download request description built by `MediaLocator` from one of the specification's media endpoints:
/// everything the transfer engine needs to issue the `GET`.
package struct MediaDownload: Sendable, Hashable {
    /// The operation the request instantiates.
    package let operation: OperationID
    /// Whether a token is sent: the authenticated endpoints need one, the legacy reads send none.
    package let auth: AuthRequirement
    /// The path under the homeserver base URL.
    package let path: EndpointPath
    /// The query items.
    package let query: [QueryItem]
    /// What is downloaded.
    package let kind: MediaDownloadKind

    /// Describes `endpoint`.
    init<E: SpecEndpoint>(_ endpoint: E, kind: MediaDownloadKind) {
        operation = E.operation
        auth = E.auth
        path = endpoint.path
        query = endpoint.query
        self.kind = kind
    }
}

/// What a media download answers when it is decoded as a response: the bytes with the headers the media
/// repository defines. Large downloads go to files through `TransferSender` instead.
package struct MediaContent: Sendable {
    /// The `Content-Type` the server declared.
    package let contentType: String?
    /// The `Content-Disposition` the server declared.
    package let contentDisposition: String?
    /// The bytes, in memory or readable by range.
    package let body: JSONBody

    /// The media content of `response`.
    package init(response: HTTPResponse) {
        contentType = response.headers.value(of: "Content-Type")
        contentDisposition = response.headers.value(of: "Content-Disposition")
        body = response.body
    }
}
