package import AppKit
internal import FabricAPI
internal import FabricCore
package import FabricMedia
package import FabricPresentation
internal import FabricProtocol

/// The media repository as the timeline's interest source (ES 1.5.2, 1.8.5): one subscription per image row, decoded
/// at the row's display size, released when the timeline lets go.
///
/// Each row follows its picture's sources in `TimelineImageSources`' order (the sender's or the server's thumbnail,
/// then the original under the automatic limit), and its tile is told every change: waiting, the picture, Load, or why
/// not with Try Again. The states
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

    /// Follows `media`'s picture through its sources (`TimelineImageSources`) and delivers each change of what its tile
    /// shows: a source that cannot give the picture hands over to the next in the same read, so a thumbnail answered 404
    /// is followed at once by the next source, and the last source's end (the picture, Load, or why not) is delivered.
    package func subscribe(_ media: MediaItem, deliver: @escaping (MediaTileState) -> Void) -> MediaInterestToken {
        lastToken &+= 1
        let token = MediaInterestToken(value: lastToken)
        let box = MediaReservation.box(for: media.media.info?.size ?? .absent)
        guard let target = try? TargetPixels(Int((CGFloat(max(box.width, box.height)) * scale).rounded())) else {
            return token
        }
        let sources = TimelineImageSources.sources(of: media, pixels: target, automaticLimit: limit.bytes)
        guard !sources.isEmpty else {
            deliver(.failed(.unavailable))
            return token
        }
        subscriptions[token] = .pending
        let repository = repository
        let consumer = consumer
        tasks.spawn { [weak self] in
            var shown: MediaTileState?
            for (index, request) in sources.enumerated() {
                let subscription = await repository.subscribe(request, for: consumer)
                guard self?.activate(subscription, for: token) == true else {
                    await repository.release(subscription)
                    return
                }
                var handOver = false
                following: for await state in subscription.states {
                    switch TimelineImageSources.step(state, last: index == sources.count - 1) {
                    case .next:
                        handOver = true
                        break following
                    case .show(let tile):
                        if tile != shown {
                            shown = tile
                            deliver(tile)
                        }
                    }
                }
                // The read ended: the source handed over, the token was released (this second release does nothing), or
                // the source went and cancelled the task, and nothing else gives the subscription back.
                await repository.release(subscription)
                guard handOver, self?.handOver(token) == true else {
                    return
                }
            }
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

    /// The token's source handed over to the next: its subscription is pending again, unless the token was released.
    private func handOver(_ token: MediaInterestToken) -> Bool {
        guard case .active = subscriptions[token] else {
            return false
        }
        subscriptions[token] = .pending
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

    /// The person pressed Try Again or Load on `token`'s tile: the source it follows is asked for now, past the automatic
    /// limit and any failure's pause.
    package func retry(_ token: MediaInterestToken) {
        guard case .active(let subscription)? = subscriptions[token] else {
            return
        }
        let repository = repository
        tasks.spawn {
            await repository.requestDownload(subscription.request.key)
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
