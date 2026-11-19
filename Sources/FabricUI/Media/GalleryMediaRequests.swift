package import FabricAPI
internal import FabricPresentation
package import FabricMedia
internal import FabricProtocol

/// The requests the gallery and the viewers make of the media repository for one entry (ES 1.5.2).
///
/// Thumbnails never download an original behind the user's back: an image, a video or a file (a document row's
/// picture) that carries a sender thumbnail shows it, an image without one shows the original only when it is small
/// enough for the automatic limit (1 MiB by default, ES 1.5.6) and declares its size, and everything else shows a
/// symbol. The original of an entry is requested only when the user opens it, and then regardless of the limits.
nonisolated package enum GalleryMediaRequests {
    /// What a cell of `entry` shows while its picture is not decoded; an image without a sender thumbnail is fetched
    /// only up to `automaticLimit` bytes (the automatic download limit). `priority` is a gallery cell's `.visible`, or the
    /// media viewer's `.userInitiated` for a viewer-size picture (1440 pixels) while it pages to a picture whose row is
    /// not drawn.
    package static func thumbnail(
        of entry: GalleryEntry, pixels: TargetPixels, automaticLimit: Int64 = AutomaticDownloadLimit.standardBytes,
        priority: RequestPriority = .visible
    ) -> ThumbnailPlan {
        switch entry.kind {
        case .image, .video, .file:
            break
        case .audio, .sticker:
            return .symbolOnly
        }
        if let thumbnail = entry.media.info?.thumbnailSource, let key = try? key(for: thumbnail, variant: .senderThumbnail) {
            return .request(
                MediaRequest(key: key, role: .content, target: .image(pixels), priority: priority, demand: .automatic))
        }
        guard case .image = entry.kind, let source = entry.media.source, let key = try? key(for: source, variant: .original),
            let limit = try? ByteCount(automaticLimit)
        else {
            return .symbolOnly
        }
        let declared = entry.media.info?.byteCount ?? .absent
        return .request(
            MediaRequest(
                key: key, role: .content, target: .image(pixels), priority: priority, demand: .automaticUpTo(limit, declared: declared)))
    }

    /// The request for the original file of `entry`, made when the user opens it: its bytes are fetched whatever
    /// their size.
    package static func original(of entry: GalleryEntry) -> OriginalPlan {
        guard let source = entry.media.source else {
            return .noSource
        }
        do {
            let key = try key(for: source, variant: .original)
            let declared = entry.media.info?.byteCount ?? .absent
            return .request(
                MediaRequest(key: key, role: .content, target: .file, priority: .userInitiated, demand: .userAction(declared: declared)))
        } catch {
            return .undecryptable(error)
        }
    }

    /// The key of `source` in `variant`.
    private static func key(for source: MediaSource, variant: MediaVariant) throws(MediaKeyOrDecryptionFailure) -> MediaResourceKey {
        let reference: MediaSourceRef
        switch source {
        case .plain(let uri):
            reference = .plain(uri)
        case .encrypted(let file):
            do {
                reference = .encrypted(try EncryptedFileRef(file))
            } catch {
                throw .decryption(error)
            }
        }
        do {
            return try MediaResourceKey(source: reference, variant: variant)
        } catch {
            throw .key(error)
        }
    }
}

/// What a gallery cell draws before and instead of a decoded picture.
nonisolated package enum ThumbnailPlan: Sendable, Equatable {
    /// Subscribe to this request and draw its image.
    case request(MediaRequest)
    /// Draw the kind's symbol: there is nothing small enough to fetch.
    case symbolOnly
}

/// How the original of an entry is requested.
nonisolated package enum OriginalPlan: Sendable, Equatable {
    /// Subscribe to this request and open the file.
    case request(MediaRequest)
    /// The message names no source.
    case noSource
    /// The attachment cannot be decrypted, so there is nothing to request.
    case undecryptable(MediaKeyOrDecryptionFailure)
}

/// Why a media key could not be built from a message's source.
nonisolated package enum MediaKeyOrDecryptionFailure: Error, Sendable, Equatable {
    /// The attachment's description is unusable (unsupported version or algorithm, malformed key, IV or hash).
    case decryption(AttachmentDecryptionFailure)
    /// The key refused the combination of source and variant.
    case key(MediaKeyError)
}
