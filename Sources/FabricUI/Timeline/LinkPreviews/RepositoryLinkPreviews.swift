package import AppKit
package import FabricMedia
internal import FabricAPI
internal import FabricCore
internal import FabricProtocol

/// The account's media repository as the timeline's preview source (ES 1.5.8, 1.5.2): previews through the
/// repository's `preview_url` fetch, which keeps answers and shares requests, and each preview's image through the
/// media pipeline like any other image, as a server thumbnail of the `previews` pool, decoded at the card's size and
/// cached on disk. The app never fetches the linked page itself.
///
/// ```swift
/// let source = RepositoryLinkPreviews(previews: repository, files: repository, scale: 2)
/// ```
package final class RepositoryLinkPreviews: LinkPreviewSource {
    /// The previews.
    private let previews: any LinkPreviewFetching
    /// The images.
    private let files: any MediaFiles
    /// The consumer image subscriptions are counted for.
    private let consumer = MediaConsumer()
    /// The backing scale images are decoded for.
    private let scale: CGFloat

    /// A source over `previews` and `files`, decoding for `scale` pixels per point.
    package init(previews: any LinkPreviewFetching, files: any MediaFiles, scale: CGFloat) {
        self.previews = previews
        self.files = files
        self.scale = scale
    }

    /// The homeserver's preview of a permitted link.
    package func preview(_ permit: PreviewPermit) async -> LinkPreviewOutcome {
        await previews.linkPreview(permit)
    }

    /// The decoded image of a preview: a server thumbnail as wide as the widest card, the first still image the
    /// pipeline delivers, or nil once it fails.
    package func image(of image: PreviewImage) async -> CGImage? {
        guard let target = try? TargetPixels(Int((LinkPreviewCardLayout.widestCard * scale).rounded())),
            let key = try? MediaResourceKey(source: .plain(image.uri), variant: .serverThumbnail(ThumbnailBucket.fitting(target, role: .preview), .still))
        else {
            return nil
        }
        let request = MediaRequest(key: key, role: .preview, target: .image(target), priority: .visible, demand: .automatic)
        let subscription = await files.subscribe(request, for: consumer)
        var decoded: CGImage?
        reading: for await state in subscription.states {
            switch state {
            case .ready(.still(let still)):
                decoded = still.image
                break reading
            case .ready(.animated(let animated)):
                decoded = animated.first.image
                break reading
            case .failed, .ready(.file):
                break reading
            case .idle, .queued, .downloading, .verifying, .decoding:
                continue
            }
        }
        await files.release(subscription)
        return decoded
    }
}

/// Where previews are fetched: the account's media repository.
nonisolated package protocol LinkPreviewFetching: Sendable {
    /// The preview of a permitted link.
    func linkPreview(_ permit: PreviewPermit) async -> LinkPreviewOutcome
}

/// The account's media repository fetches previews.
extension MediaRepository: LinkPreviewFetching {}
