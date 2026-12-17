package import AppKit
package import FabricAPI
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
    /// The largest original fetched without the person asking, in either kind of room.
    private let limit: AutomaticDownloadLimit
    /// The reading tasks.
    private let tasks = ModelTasks()
    /// The subscriptions per token.
    private var subscriptions: [MediaInterestToken: SubscriptionSlot] = [:]
    /// What each token follows, so a change of the limit follows it again under the new one.
    private var followed: [MediaInterestToken: FollowedPicture] = [:]
    /// The number of the last token.
    private var lastToken: UInt64 = 0
    /// The still pictures delivered, by address, so a row asked for again (its conversation shown again) draws its
    /// picture in its first frame (`keptTile(for:)`), not its placeholder.
    package let kept: KeptPictures

    package var uploadPictures: KeptPictures? { kept }

    /// A source over `repository`, decoding for `scale` points per pixel, fetching originals up to `limit`, keeping the
    /// pictures it delivers in `kept`.
    package init(
        repository: any MediaFiles, scale: CGFloat, limit: AutomaticDownloadLimit = AutomaticDownloadLimit(),
        kept: KeptPictures = KeptPictures(cap: KeptPictures.timelineCap)
    ) {
        self.repository = repository
        self.scale = scale
        self.limit = limit
        self.kept = kept
        limit.observe { [weak self] in
            self?.limitChanged()
        }
    }

    /// The reading tasks and the releases that end them still running (tests and diagnostics): none once every token
    /// was released and the repository finished its streams.
    package var tasksRunning: Int {
        tasks.count
    }

    /// Follows `media`'s picture through its sources (`TimelineImageSources`) and delivers each change of what its tile
    /// shows: a source that cannot give the picture hands over to the next in the same read, so a thumbnail answered 404
    /// is followed at once by the next source, and the last source's end (the picture, Load, or why not) is delivered.
    package func subscribe(_ media: MediaItem, priority: RequestPriority, deliver: @escaping (MediaTileState) -> Void) -> MediaInterestToken {
        lastToken &+= 1
        let token = MediaInterestToken(value: lastToken)
        let box = MediaReservation.box(for: media.media.info?.size ?? .absent)
        guard let target = try? TargetPixels(Int((CGFloat(max(box.width, box.height)) * scale).rounded())) else {
            return token
        }
        followed[token] = FollowedPicture(
            media: media, target: target, priority: priority, deliver: deliver, generation: 0, standing: SubscriptionStanding())
        follow(token)
        return token
    }

    /// Starts following `token`'s picture under the limit as it is now.
    private func follow(_ token: MediaInterestToken) {
        guard let picture = followed[token] else {
            return
        }
        let isVideo = picture.media.kind == .video
        let automaticLimit = limit.bytes
        let candidates = TimelineImageSources.sources(of: picture.media, pixels: picture.target, automaticLimit: automaticLimit, priority: picture.priority)
        let kept = kept
        let address = Self.address(of: picture.media)
        let deliverTile = picture.deliver
        let deliver: (MediaTileState) -> Void = { tile in
            if case .picture(let image) = tile, let address {
                kept.keep(image, for: address)
            }
            deliverTile(tile)
        }
        guard !candidates.isEmpty else {
            Self.logSources(candidates, limit: automaticLimit)
            if !isVideo {
                deliver(.failed(.unavailable))
            }
            return
        }
        let generation = picture.generation
        let media = picture.media
        let target = picture.target
        let priority = picture.priority
        let standing = picture.standing
        subscriptions[token] = .pending
        let repository = repository
        let consumer = consumer
        let currentLimit = limit.now
        tasks.spawn { [weak self] in
            // A server before v1.11 gives no animated thumbnail: a picture that may move plays from its original there.
            let endpoint = await repository.endpointGeneration
            let planned =
                !isVideo && endpoint == .legacy
                ? TimelineImageSources.sources(of: media, pixels: target, automaticLimit: automaticLimit, priority: priority, animatedThumbnails: false)
                : candidates
            // Keep the live limit on picture originals. Video posters have their own size cap.
            let sources = isVideo ? planned : planned.map { $0.following(currentLimit) }
            Self.logSources(sources, limit: automaticLimit)
            let wantsAnimation = !isVideo && TimelineImageSources.expectsAnimation(media.media.info)
            var fallback: MediaTileState?
            var shown: MediaTileState?
            for (index, request) in sources.enumerated() {
                // A follow the limit replaced before it reached the repository asks for nothing.
                guard self?.isCurrent(token, generation: generation) == true else {
                    return
                }
                let subscription = await repository.subscribe(request, for: consumer, while: standing)
                guard self?.activate(subscription, for: token, generation: generation) == true else {
                    await repository.release(subscription)
                    return
                }
                var handOver = false
                following: for await state in subscription.states {
                    let last = index == sources.count - 1
                    let step = TimelineImageSources.step(state, last: last)
                    if wantsAnimation, !last, request.key.variant != .original {
                        switch step {
                        case .show(.picture(let image)):
                            let tile = fallback ?? .picture(image)
                            fallback = tile
                            if tile != shown {
                                shown = tile
                                deliver(tile)
                            }
                            handOver = true
                            break following
                        case .show(.failed):
                            handOver = true
                            break following
                        default: break
                        }
                    }
                    switch step {
                    case .next:
                        Log.ui.notice("a picture's \(PictureSourceKind(request), privacy: .public) cannot give it: the next source is asked")
                        handOver = true
                        break following
                    case .show(.failed) where isVideo, .show(.needsLoad) where isVideo:
                        break
                    case .show(let tile):
                        let next = Self.preserving(fallback, while: tile)
                        if case .animation = tile {
                            fallback = nil
                        }
                        if next != shown {
                            shown = next
                            if case .needsLoad = next {
                                Self.logWaiting(request)
                            }
                            deliver(next)
                        }
                    }
                }
                // The read ended: the source handed over, the token was released or followed again (this second release
                // does nothing), or the source went and cancelled the task, and nothing else gives the subscription back.
                await repository.release(subscription)
                guard handOver, self?.handOver(token, generation: generation) == true else {
                    return
                }
            }
        }
    }

    /// Keeps a displayed thumbnail while looking for a source that can animate it.
    private static func preserving(_ fallback: MediaTileState?, while tile: MediaTileState) -> MediaTileState {
        switch tile {
        case .picture, .animation: tile
        case .waiting, .needsLoad, .failed: fallback ?? tile
        }
    }

    /// The limit changed: every followed picture is followed again under the new one, so a picture waiting for Load
    /// starts when the limit rises above its size and one not yet asked for waits when it falls below.
    private func limitChanged() {
        Log.ui.notice("the automatic download limit changed to \(self.limit.bytes, privacy: .public) bytes: \(self.followed.count, privacy: .public) pictures follow it")
        for token in Array(followed.keys) {
            guard var picture = followed[token], picture.media.kind != .video else {
                continue
            }
            picture.generation &+= 1
            // The follow being replaced may still be on its way to the repository: it counts for nothing there.
            picture.standing.end()
            picture.standing = SubscriptionStanding()
            followed[token] = picture
            if case .active(let subscription)? = subscriptions.removeValue(forKey: token) {
                let repository = repository
                tasks.spawn {
                    await repository.release(subscription)
                }
            }
            follow(token)
        }
    }

    /// The still picture last delivered for `media`'s address, if it is still kept: what its tile can show at once,
    /// before the repository answers.
    package func keptTile(for media: MediaItem) -> MediaTileState? {
        Self.address(of: media).flatMap(kept.picture(of:)).map(MediaTileState.picture)
    }

    /// The address a picture is kept under: its file's, encrypted or not.
    private static func address(of media: MediaItem) -> MxcUri? {
        switch media.media.source {
        case .plain(let uri)?: uri
        case .encrypted(let file)?: file.url
        case nil: nil
        }
    }

    /// Whether `generation` is still the follow of `token`.
    private func isCurrent(_ token: MediaInterestToken, generation: UInt64) -> Bool {
        followed[token]?.generation == generation
    }

    /// Records `subscription` as the one of `token` and answers whether the token still wants it: false when it was
    /// released, or followed again, while the repository answered. A method, so the reading task holds the source for
    /// this call only.
    private func activate(_ subscription: MediaSubscription, for token: MediaInterestToken, generation: UInt64) -> Bool {
        guard isCurrent(token, generation: generation), case .pending = subscriptions[token] else {
            return false
        }
        subscriptions[token] = .active(subscription)
        if followed[token]?.priority == .visible { subscription.opening?.promote(to: .visible) }
        return true
    }

    /// The token's source handed over to the next: its subscription is pending again, unless the token was released or
    /// followed again.
    private func handOver(_ token: MediaInterestToken, generation: UInt64) -> Bool {
        guard isCurrent(token, generation: generation), case .active = subscriptions[token] else {
            return false
        }
        subscriptions[token] = .pending
        return true
    }

    /// Releases the subscription of `token`.
    package func release(_ token: MediaInterestToken) {
        followed[token]?.standing.end()
        followed[token] = nil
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
    package func becameVisible(_ token: MediaInterestToken) {
        followed[token]?.priority = .visible
        if case .active(let subscription) = subscriptions[token] {
            subscription.opening?.promote(to: .visible)
        }
    }

    package func retry(_ token: MediaInterestToken) {
        guard case .active(let subscription)? = subscriptions[token] else {
            return
        }
        let repository = repository
        tasks.spawn {
            await repository.requestDownload(subscription.request.key)
        }
    }

    /// One line for a picture's sources: their kinds in order and the limit of an original, no content.
    private static func logSources(_ sources: [MediaRequest], limit: Int64) {
        let kinds = PictureSources(kinds: sources.map(PictureSourceKind.init))
        Log.ui.notice("a picture follows \(kinds, privacy: .public) (limit \(limit, privacy: .public) bytes)")
    }

    /// One line for a picture whose only source waits for Load: its kind, the limit and the declared size, no content.
    private static func logWaiting(_ request: MediaRequest) {
        let kind = PictureSourceKind(request)
        guard case .automaticUpTo(let limit, let declared) = request.demand, case .valid(let size) = declared else {
            Log.ui.notice("a picture's \(kind, privacy: .public) waits for Load (no size declared, or none fetched without asking)")
            return
        }
        Log.ui.notice("a picture's \(kind, privacy: .public) waits for Load: \(size.value, privacy: .public) bytes declared, limit \(limit.value, privacy: .public)")
    }
}

/// The kind of source a picture row asks for, for the log: a case name, never content.
nonisolated enum PictureSourceKind: String, PublicLogValue {
    /// An unencrypted original.
    case plainOriginal = "plain original"
    case encryptedOriginal = "encrypted original"
    /// The sender's unencrypted thumbnail.
    case plainSenderThumbnail = "plain sender's thumbnail"
    case encryptedSenderThumbnail = "encrypted sender's thumbnail"
    case serverThumbnail = "server thumbnail"

    /// The kind `request` asks for.
    init(_ request: MediaRequest) {
        let encrypted: Bool =
            switch request.key.source {
            case .encrypted: true
            case .plain: false
            }
        switch request.key.variant {
        case .original: self = encrypted ? .encryptedOriginal : .plainOriginal
        case .senderThumbnail: self = encrypted ? .encryptedSenderThumbnail : .plainSenderThumbnail
        case .serverThumbnail: self = .serverThumbnail
        }
    }

    /// The case's name.
    var description: String { rawValue }
}

/// The kinds of source a picture follows, in order, for the log: case names only.
nonisolated struct PictureSources: PublicLogValue {
    let kinds: [PictureSourceKind]

    /// "server thumbnail, then plain original", or "no source".
    var description: String {
        kinds.isEmpty ? "no source" : kinds.map(\.rawValue).joined(separator: ", then ")
    }
}

/// A picture a token follows.
private struct FollowedPicture {
    /// The message.
    let media: MediaItem
    /// Its tile's pixels.
    let target: TargetPixels
    /// How urgently: a row on screen, or one near it.
    var priority: RequestPriority
    /// Where its tile states go.
    let deliver: (MediaTileState) -> Void
    /// Raised each time the limit makes it followed again; a follow of an earlier one asks for nothing more.
    var generation: UInt64
    /// The standing of the current follow's subscriptions, ended when the follow is replaced or the picture released.
    var standing: SubscriptionStanding
}

/// A subscription as the source holds it.
nonisolated private enum SubscriptionSlot {
    /// Asked for; the repository has not answered.
    case pending
    case active(MediaSubscription)
}
