package import AppKit
internal import FabricAPI
internal import FabricCore
package import FabricMedia
package import FabricPresentation
internal import FabricProtocol

/// The media repository as the timeline's interest source (ES 1.5.2, 1.8.5): one subscription per image row, decoded
/// at the row's display size, released when the timeline lets go.
///
/// Plain images ask for the server thumbnail of the bucket that fits the reserved box; encrypted images ask for the
/// original under the automatic-download limit (ES 1.5.6), so a large encrypted file waits for the user. The states
/// are read in a task the source owns; releasing the token releases the repository's subscription, which ends that
/// task and lets a running download linger for 2 s before it is cancelled.
///
/// A reading task holds the source only while it records its subscription, never across the read (C77, CR-W13-170):
/// a task that held it there would keep the source, and so itself, alive after the window or session that owned the
/// source let go. Once the owners let go, the source goes, its tasks are cancelled with it, and each gives its
/// subscription back to the repository before it ends.
package final class RepositoryMediaInterest: MediaInterestSource {
    /// The account's media repository (a counting wrapper in tests).
    private let repository: any MediaFiles
    /// The consumer subscriptions are counted for.
    private let consumer = MediaConsumer()
    /// The backing scale images are decoded for.
    private let scale: CGFloat
    /// The largest encrypted image fetched without the user asking.
    private let limit: AutomaticDownloadLimit
    /// The reading tasks.
    private let tasks = ModelTasks()
    /// The subscriptions per token.
    private var subscriptions: [MediaInterestToken: SubscriptionSlot] = [:]
    /// The number of the last token.
    private var lastToken: UInt64 = 0

    /// A source over `repository`, decoding for `scale` points per pixel, fetching encrypted images up to `limit`.
    package init(repository: any MediaFiles, scale: CGFloat, limit: AutomaticDownloadLimit = AutomaticDownloadLimit()) {
        self.repository = repository
        self.scale = scale
        self.limit = limit
    }

    /// The reading tasks and the releases that end them still running (tests and diagnostics): none once every token
    /// was released and the repository finished its streams.
    package var tasksRunning: Int {
        tasks.count
    }

    /// Subscribes to `media`'s image and delivers each decoded still image.
    package func subscribe(_ media: MediaItem, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        lastToken &+= 1
        let token = MediaInterestToken(value: lastToken)
        guard let request = request(for: media) else {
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

    /// The request of an image row: the thumbnail bucket of its box for plain media, the original under the automatic
    /// limit for encrypted media; nil when the event names no usable source.
    private func request(for media: MediaItem) -> MediaRequest? {
        let box = MediaReservation.box(for: media.media.info?.size ?? .absent)
        guard let source = media.media.source, let target = try? TargetPixels(Int((CGFloat(max(box.width, box.height)) * scale).rounded())) else {
            return nil
        }
        switch source {
        case .plain(let uri):
            let bucket = ThumbnailBucket.fitting(target, role: .content)
            guard let key = try? MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(bucket, .still)) else {
                return nil
            }
            return MediaRequest(key: key, role: .content, target: .image(target), priority: .visible, demand: .automatic)
        case .encrypted(let file):
            guard let reference = try? EncryptedFileRef(file), let key = try? MediaResourceKey(source: .encrypted(reference), variant: .original),
                let limit = try? ByteCount(limit.bytes)
            else {
                return nil
            }
            let declared = media.media.info?.byteCount ?? .absent
            return MediaRequest(key: key, role: .content, target: .image(target), priority: .visible, demand: .automaticUpTo(limit, declared: declared))
        }
    }
}

/// A subscription as the source holds it.
nonisolated private enum SubscriptionSlot {
    /// Asked for; the repository has not answered.
    case pending
    /// Active.
    case active(MediaSubscription)
}
