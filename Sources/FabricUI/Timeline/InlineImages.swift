package import AppKit
internal import FabricAPI
internal import FabricCore
package import FabricMedia
internal import FabricPresentation
package import FabricTextLayout

/// Where message text gets the images of its inline pictures and custom emotes (`image_packs.md`, ES 1.7.4): the
/// account's media repository in the app, a recorder in tests.
package protocol InlineImageSource: AnyObject {
    /// Subscribes to `image` decoded for `pixels` pixels on its longer side and delivers each image until the token is
    /// released.
    func subscribe(_ image: InlineImage, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken
    /// Releases the subscription of `token`.
    func release(_ token: MediaInterestToken)
}

/// The media repository as the source of inline images: the server thumbnail of the bucket that fits the slot, from
/// the content pool, fetched without the user asking (an emote or inline picture is at most two line heights tall).
///
/// Inline images are always plain `mxc` (the sanitizer turns any other source into its alt text), so the encrypted
/// download limit of ES 1.5.6 never applies. An animated image delivers its first frame only: Fabric takes the
/// specification's permission to pause animations (`image_packs.md`: clients MAY pause animations) for every inline
/// image, as the timeline's image rows do.
///
/// A reading task holds the source only while it records its subscription, never across the read (C77, CR-W13-170):
/// a task that held it there would keep the source, and so itself, alive after the window or session that owned the
/// source let go. Once the owners let go, the source goes, its tasks are cancelled with it, and each gives its
/// subscription back to the repository before it ends.
///
/// ```swift
/// let images = RepositoryInlineImages(repository: surface.media.repository)
/// let inline = TimelineInlineImages(source: images, scale: 2)
/// ```
package final class RepositoryInlineImages: InlineImageSource {
    /// The account's media repository (a counting wrapper in tests).
    private let repository: any MediaFiles
    /// The consumer subscriptions are counted for.
    private let consumer = MediaConsumer()
    /// The reading tasks.
    private let tasks = ModelTasks()
    /// The subscriptions per token.
    private var subscriptions: [MediaInterestToken: InlineImageSlot] = [:]
    /// The number of the last token.
    private var lastToken: UInt64 = 0

    /// A source over `repository`.
    package init(repository: any MediaFiles) {
        self.repository = repository
    }

    /// The reading tasks and the releases that end them still running (tests and diagnostics): none once every token
    /// was released and the repository finished its streams.
    package var tasksRunning: Int {
        tasks.count
    }

    /// The request of an inline image shown `pixels` pixels on its longer side: the plain server thumbnail of the
    /// content bucket that covers it, fetched automatically at visible priority; nil when `pixels` is not a usable size.
    package static func request(for image: InlineImage, pixels: Int) -> MediaRequest? {
        guard let target = try? TargetPixels(max(pixels, 1)),
            let key = try? MediaResourceKey(
                source: .plain(image.source), variant: .serverThumbnail(ThumbnailBucket.fitting(target, role: .content), .still))
        else {
            return nil
        }
        return MediaRequest(key: key, role: .content, target: .image(target), priority: .visible, demand: .automatic)
    }

    /// Subscribes to `image` at the bucket that fits `pixels` and delivers each decoded image (an animation's first
    /// frame).
    package func subscribe(_ image: InlineImage, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        lastToken &+= 1
        let token = MediaInterestToken(value: lastToken)
        guard let request = Self.request(for: image, pixels: pixels) else {
            return token
        }
        subscriptions[token] = .pending
        let repository = repository
        let consumer = consumer
        tasks.spawn { [weak self] in
            let subscription = await repository.subscribe(request, for: consumer)
            if self?.activate(subscription, for: token) == true {
                for await state in subscription.states {
                    if case .ready(.still(let decoded)) = state {
                        deliver(decoded.image)
                    }
                    if case .ready(.animated(let animated)) = state {
                        deliver(animated.first.image)
                    }
                }
            }
            // The read ended: the token was released (this second release does nothing), or the source went and
            // cancelled the task, and nothing else gives the subscription back.
            await repository.release(subscription)
        }
        return token
    }

    /// Records `subscription` as the one of `token` and answers whether the token still wants it: false when it was
    /// released while the repository answered. A method, so the reading task holds the source for this call only.
    private func activate(_ subscription: MediaSubscription, for token: MediaInterestToken) -> Bool {
        guard case .pending = subscriptions[token] else {
            return false
        }
        subscriptions[token] = .active(subscription)
        return true
    }

    /// Releases the subscription of `token`.
    package func release(_ token: MediaInterestToken) {
        guard let slot = subscriptions.removeValue(forKey: token), case .active(let subscription) = slot else {
            return
        }
        let repository = repository
        tasks.spawn {
            await repository.release(subscription)
        }
    }
}

/// A subscription as the repository source holds it.
nonisolated private enum InlineImageSlot {
    /// Asked for; the repository has not answered.
    case pending
    /// Active.
    case active(MediaSubscription)
}

/// The inline images of the timeline's message texts (ES 1.7.4, 1.8.5): each text view subscribes to the images of
/// the text it shows and releases them when it shows another text or none, and the timeline releases every one at
/// once when it stops or switches rooms, so no interest outlives its row (C78).
///
/// It converts a slot's size in points to pixels at the window's backing scale and drops a delivery for an interest
/// already released.
///
/// ```swift
/// let inline = TimelineInlineImages(source: RepositoryInlineImages(repository: repository), scale: 2)
/// let token = inline.subscribe(image, points: 18) { image in view.show(image) }
/// inline.release(token)
/// ```
package final class TimelineInlineImages {
    /// The largest side in pixels asked for; a slot is at most a few line heights, so only a corrupt size reaches it,
    /// and the conversion to an integer can never trap.
    private static let largestSide: CGFloat = 16_384
    /// Where interest is registered.
    private let source: any InlineImageSource
    /// Backing pixels per point.
    private let scale: CGFloat
    /// The source's token behind each token handed out; a token is present from the moment it is asked for, so a
    /// source that delivers during `subscribe` is heard.
    private var held: [MediaInterestToken: HeldInlineImage] = [:]
    /// The number of the last token.
    private var lastToken: UInt64 = 0
    /// Counts for tests and diagnostics.
    package private(set) var statistics = MediaInterestStatistics()

    /// Interest registered with `source`, at `scale` pixels per point.
    package init(source: any InlineImageSource, scale: CGFloat) {
        self.source = source
        self.scale = scale
    }

    /// The number of interests held now.
    package var heldCount: Int {
        held.count
    }

    /// Subscribes to `image` for a slot `points` points on its longer side; images go to `deliver` until the token is
    /// released here or by `releaseAll`.
    package func subscribe(_ image: InlineImage, points: Double, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        lastToken &+= 1
        let token = MediaInterestToken(value: lastToken)
        held[token] = .asking
        statistics.subscriptions += 1
        statistics.mostHeld = max(statistics.mostHeld, held.count)
        let scaled = (CGFloat(points) * scale).rounded(.up)
        let pixels = scaled.isFinite ? Int(min(max(scaled, 1), Self.largestSide)) : 1
        let issued = source.subscribe(image, pixels: pixels) { [weak self] decoded in
            guard self?.held[token] != nil else {
                return
            }
            deliver(decoded)
        }
        held[token] = .issued(issued)
        return token
    }

    /// Releases `token`; a token already released (by `releaseAll`) is ignored.
    package func release(_ token: MediaInterestToken) {
        guard let interest = held.removeValue(forKey: token) else {
            return
        }
        release(interest)
    }

    /// Releases every interest (the timeline stopped or shows another room).
    package func releaseAll() {
        let interests = held.values
        held.removeAll()
        for interest in interests {
            release(interest)
        }
    }

    /// Releases one interest with the source.
    private func release(_ interest: HeldInlineImage) {
        statistics.releases += 1
        if case .issued(let issued) = interest {
            source.release(issued)
        }
    }

    /// A timeline that goes with its window (nothing stopped it first) gives its inline image interest back too, so no
    /// interest outlives the window it served (C77, C78; CR-W13-170).
    isolated deinit {
        for case .issued(let issued) in held.values {
            source.release(issued)
        }
    }
}

/// One interest of the timeline's inline images.
nonisolated private enum HeldInlineImage {
    /// Being asked for: the source has not returned its token yet.
    case asking
    /// The source's token.
    case issued(MediaInterestToken)
}
