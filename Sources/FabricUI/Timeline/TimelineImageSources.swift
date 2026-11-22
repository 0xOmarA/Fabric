package import AppKit
package import FabricAPI
package import FabricMedia
package import FabricPresentation
package import FabricProtocol
internal import FabricStrings

/// What a picture row's tile shows (owner's report of 2026-11-16; DESIGN C42): never nothing.
nonisolated package enum MediaTileState: Equatable, Sendable {
    /// No picture yet: the message's blurred preview when it carries one, else the tile with the file's name.
    case waiting
    /// The picture, decoded at the tile's size.
    case picture(CGImage)
    /// An animated picture, its first frame decoded at the tile's size and the others on demand.
    case animation(AnimatedImage)
    /// The only source is the original and it is larger than the automatic download limit: the tile names the file and
    /// its size and offers Load.
    case needsLoad(DeclaredByteCount)
    /// The picture could not be had: the tile says why, with Try Again when trying again can help.
    case failed(MediaTileFailure)
}

/// Why a tile has no picture, as the row says it.
nonisolated package enum MediaTileFailure: Sendable, Hashable {
    /// No connection, a timeout, a server error, too many requests: it may pass.
    case connection
    /// The server has no such file, or refused it.
    case unavailable
    /// The server refused the size.
    case tooLarge
    /// The bytes do not match what the sender uploaded.
    case damaged
    /// The attachment's key cannot open it.
    case cannotDecrypt
    /// The bytes are not a picture Fabric can draw.
    case cannotShow
    /// The media cache could not be written.
    case storage
    /// The server sent far more than the message declared, and the download was stopped (`ReceivedMediaBounds`).
    case largerThanDeclared
    /// Nothing declared the picture's size and it passed what Fabric fetches without asking (`ReceivedMediaBounds`).
    case largerThanFetchedAutomatically

    /// The failure of the repository's `failure`.
    package init(_ failure: MediaFailure) {
        switch failure {
        case .network(.rejected(.tooLarge, _)), .tooLarge: self = .tooLarge
        case .network(.rejected(_, _)), .network(.interactiveAuthRequired), .network(.protocolViolation): self = .unavailable
        case .network: self = .connection
        case .notYetUploaded: self = .connection
        case .hashMismatch: self = .damaged
        case .decryptionFailed: self = .cannotDecrypt
        case .unsupportedFormat, .tooManyPixels: self = .cannotShow
        case .storage: self = .storage
        case .awaitingUserAction: self = .unavailable
        case .largerThanAllowed(.declared): self = .largerThanDeclared
        case .largerThanAllowed(.undeclared), .largerThanAllowed(.requestLayer): self = .largerThanFetchedAutomatically
        }
    }

    /// Whether Try Again can help: not for damaged bytes, a key that cannot open them or a format Fabric cannot draw.
    package var canRetry: Bool {
        switch self {
        case .connection, .unavailable, .tooLarge, .storage: true
        case .damaged, .cannotDecrypt, .cannotShow, .largerThanDeclared, .largerThanFetchedAutomatically: false
        }
    }

    /// The row's words for it.
    package var words: String {
        switch self {
        case .connection: L10n.mediaTileFailedConnection()
        case .unavailable: L10n.mediaTileFailedUnavailable()
        case .tooLarge: L10n.mediaTileFailedTooLarge()
        case .damaged: L10n.mediaTileFailedDamaged()
        case .cannotDecrypt: L10n.mediaTileFailedCannotDecrypt()
        case .cannotShow: L10n.mediaTileFailedCannotShow()
        case .storage: L10n.mediaTileFailedStorage()
        case .largerThanDeclared: L10n.mediaTileFailedLargerThanDeclared()
        case .largerThanFetchedAutomatically: L10n.mediaTileFailedLargerThanFetched()
        }
    }
}

/// Where a picture row's pixels come from, smallest enough first (owner's report of 2026-11-16, the lead's order): the
/// sender's thumbnail (`info.thumbnail_file` in an encrypted room; in an unencrypted one the server's thumbnail at the
/// tile's size, then the sender's `thumbnail_url`), and the original only when no thumbnail can be had. A source that
/// cannot give the picture for good (404, a refusal, damaged or undrawable bytes) hands over to the next at once; the
/// last source's end is what the tile shows. The blurred preview the event carries needs no request and is drawn by the
/// tile while these run (`BlurPreview`).
///
/// An encrypted thumbnail is fetched as the original is: its ciphertext's hash is checked against the event's before
/// anything is cached, decrypted or drawn (`MediaRepository`, C61).
///
/// ```swift
/// let sources = TimelineImageSources.sources(of: media, pixels: target, automaticLimit: limit.bytes)
/// ```
nonisolated package enum TimelineImageSources {
    /// The requests of `media`'s picture at `pixels`, in the order they are tried; empty when the message names no usable
    /// source. `automaticLimit` is the automatic download limit of originals in either kind of room (Settings › Media); a
    /// thumbnail is fetched whatever it says.
    ///
    /// `animatedThumbnails` says whether the server can give an animated thumbnail (v1.11 or later, or not yet known). On a
    /// server that cannot, a picture that may move asks its original first, which plays when it is within the automatic
    /// limit or already on this Mac (DESIGN C42); otherwise it hands over to the still thumbnails at once and the tile is
    /// an ordinary still picture, with no play circle, whose viewer plays it. The original is asked again last, so a
    /// picture whose thumbnails fail still offers Load.
    package static func sources(
        of media: MediaItem, pixels: TargetPixels, automaticLimit: Int64, priority: RequestPriority = .visible, animatedThumbnails: Bool = true
    ) -> [MediaRequest] {
        let message = media.media
        if media.kind == .video {
            return videoSources(message, pixels: pixels, priority: priority)
        }
        let declared = message.info?.byteCount ?? .absent
        var requests: [MediaRequest] = []
        switch message.source {
        case .plain(let uri)?:
            let bucket = ThumbnailBucket.fitting(pixels, role: .content)
            let mayMove = Self.animation(of: message.info) == .animatedIfAvailable
            var original: MediaRequest?
            if let key = try? MediaResourceKey(source: .plain(uri), variant: .original), let limit = try? ByteCount(automaticLimit) {
                original = request(key, pixels: pixels, priority: priority, demand: .automaticUpTo(limit, declared: declared))
            }
            if mayMove, !animatedThumbnails, let original {
                requests.append(original)
            }
            let animation: ThumbnailAnimation = mayMove && animatedThumbnails ? .animatedIfAvailable : .still
            if let key = try? MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(bucket, animation)) {
                requests.append(request(key, pixels: pixels, priority: priority, demand: .automatic))
            }
            if case .plain(let thumbnail)? = message.info?.thumbnailSource,
                let key = try? MediaResourceKey(source: .plain(thumbnail), variant: .senderThumbnail)
            {
                requests.append(request(key, pixels: pixels, priority: priority, demand: .automatic))
            }
            if let original {
                requests.append(original)
            }
        case .encrypted(let file)?:
            if case .encrypted(let thumbnail)? = message.info?.thumbnailSource, let reference = try? EncryptedFileRef(thumbnail),
                let key = try? MediaResourceKey(source: .encrypted(reference), variant: .senderThumbnail)
            {
                requests.append(request(key, pixels: pixels, priority: priority, demand: .automatic))
            }
            if let reference = try? EncryptedFileRef(file), let key = try? MediaResourceKey(source: .encrypted(reference), variant: .original),
                let limit = try? ByteCount(automaticLimit)
            {
                requests.append(request(key, pixels: pixels, priority: priority, demand: .automaticUpTo(limit, declared: declared)))
            }
        case nil:
            break
        }
        return requests
    }

    /// Whether a still thumbnail should be upgraded to the original. PNG and WebP commonly carry stills;
    /// an explicit animation hint also covers those formats without doubling ordinary still-image downloads.
    static func expectsAnimation(_ info: MediaInfo?) -> Bool {
        if let isAnimated = info?.isAnimated {
            return isAnimated
        }
        guard case .hint(let type)? = info?.mimeType else {
            return false
        }
        return type.type == "image" && (type.subtype == "gif" || type.subtype == "apng")
    }

    /// The kinds of picture that may move: their server thumbnail is asked with `animated=true` (DESIGN C42; a server that
    /// cannot animate it answers a still thumbnail, and the decoded frame count decides).
    static let animatable: Set<String> = ["image/gif", "image/webp", "image/apng", "image/png"]

    /// The server thumbnail's animation for a picture declared by `info`: the sender's `is_animated` when it says, else
    /// animated for the kinds that may move.
    static func animation(of info: MediaInfo?) -> ThumbnailAnimation {
        switch info?.isAnimated {
        case true?: return .animatedIfAvailable
        case false?: return .still
        case nil: break
        }
        guard case .hint(let type)? = info?.mimeType, animatable.contains(type.type + "/" + type.subtype) else {
            return .still
        }
        return .animatedIfAvailable
    }

    /// A video uses the sender's picture first. When its size allows, the original can supply a local poster.
    private static func videoSources(_ message: MediaMessage, pixels: TargetPixels, priority: RequestPriority) -> [MediaRequest] {
        var requests: [MediaRequest] = []
        if let source = videoThumbnail(message), let key = try? MediaResourceKey(source: source, variant: .senderThumbnail) {
            requests.append(request(key, pixels: pixels, priority: priority, demand: .automatic))
        }
        if let source = message.source.flatMap(resource), let key = try? MediaResourceKey(source: source, variant: .original),
            case .valid(let size)? = message.info?.byteCount,
            let limit = try? ByteCount(MediaRequest.videoPosterByteLimit), size <= limit
        {
            requests.append(
                MediaRequest(key: key, role: .content, target: .videoPoster(pixels), priority: priority, demand: .automaticUpTo(limit, declared: .valid(size))))
        }
        return requests
    }

    /// A plain thumbnail cannot stand in for an encrypted attachment.
    private static func videoThumbnail(_ message: MediaMessage) -> MediaSourceRef? {
        guard let thumbnail = message.info?.thumbnailSource else {
            return nil
        }
        if case .encrypted? = message.source, case .plain = thumbnail {
            return nil
        }
        return resource(thumbnail)
    }

    /// The repository's source, after checking the attachment key.
    private static func resource(_ source: MediaSource) -> MediaSourceRef? {
        switch source {
        case .plain(let uri): .plain(uri)
        case .encrypted(let file): (try? EncryptedFileRef(file)).map { .encrypted($0) }
        }
    }

    /// What a row does with `state` of the source it follows: show a tile state, hand over to the next source, or keep
    /// following. `last` says whether a next source exists.
    package static func step(_ state: MediaFetchState, last: Bool) -> TileSourceStep {
        switch state {
        case .ready(.still(let decoded)):
            return .show(.picture(decoded.image))
        case .ready(.animated(let animated)):
            return .show(.animation(animated))
        case .failed(.awaitingUserAction(let declared), _):
            return last ? .show(.needsLoad(declared)) : .next
        case .failed(let failure, .onUserAction):
            return last ? .show(.failed(MediaTileFailure(failure))) : .next
        case .failed(let failure, .at), .failed(let failure, .afterNetworkChange):
            // A failure that may pass: the repository tries again at its pace while the row keeps its interest; the row
            // says so meanwhile, with Try Again to ask at once.
            return .show(.failed(MediaTileFailure(failure)))
        case .ready(.file), .idle, .queued, .downloading, .verifying, .decoding:
            return .show(.waiting)
        }
    }

    /// The request of `key` for a tile of `pixels` at `priority`.
    private static func request(_ key: MediaResourceKey, pixels: TargetPixels, priority: RequestPriority, demand: MediaDemand) -> MediaRequest {
        MediaRequest(key: key, role: .content, target: .image(pixels), priority: priority, demand: demand)
    }
}

/// What a row does with one state of the source it follows.
nonisolated package enum TileSourceStep: Equatable, Sendable {
    /// Show this.
    case show(MediaTileState)
    /// This source cannot give the picture: try the next one now.
    case next
}
