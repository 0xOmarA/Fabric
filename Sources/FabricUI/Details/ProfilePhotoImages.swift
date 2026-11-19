package import AppKit
internal import FabricAPI
package import FabricCore
package import FabricMedia
internal import FabricPresentation

/// Where the profile card's, the profile panel's and the person page's photo comes from (DESIGN.md 3.13.3, the owner's
/// report R15 of 2026-11-17): the server's thumbnail of the avatar at the size the photo is drawn, scaled, not cropped,
/// from the account's media repository, cached in the avatars pool and downloaded without the user asking as every
/// avatar is (MEDIA-05); the avatar's original only when the server has no thumbnail of it. A person's original can be a
/// phone photo of several megabytes, which the card's 144 pixels and the panel's 512 never need; only the media viewer
/// asks for an original. The room list's crops (`RepositoryRoomAvatars`) are 96 pixels at most, soft at 240 pt.
///
/// A reading task holds the source only while it records its subscription, never across the read, as
/// `RepositoryRoomAvatars` holds its own (C77, CR-W13-170): a task that held it there kept the source, and so itself,
/// alive after the panel that owned it went, one tracked task left alive at the end of a design scene that showed a
/// person's photo (`detailsRenderPerKindAndTab`). Once the owners let go, the source goes, its tasks are cancelled with
/// it, and each gives its subscription back to the repository before it ends.
///
/// ```swift
/// let photos = ProfilePhotoImages(repository: surface.media.repository)
/// let token = photos.subscribe(uri, pixels: 480) { image in panel.show(content.with(photo: image)) }
/// ```
package final class ProfilePhotoImages: RoomAvatarImages {
    /// The repository.
    private let repository: MediaRepository
    /// The pictures the account's window has shown, drawn at once and kept again when this source decodes one.
    private let kept: KeptPictures
    /// The consumer subscriptions are counted for.
    private let consumer = MediaConsumer()
    /// The reading tasks.
    private let tasks = ModelTasks()
    /// The subscriptions per token.
    private var subscriptions: [MediaInterestToken: ProfilePhotoSlot] = [:]
    /// The number of the last token.
    private var lastToken: UInt64 = 0

    /// A source over `repository`, drawing first what `kept` holds.
    package init(repository: MediaRepository, kept: KeptPictures = KeptPictures()) {
        self.repository = repository
        self.kept = kept
    }

    /// The subscriptions held and not released (tests and diagnostics).
    package var openSubscriptions: Int {
        subscriptions.count
    }

    /// Subscribes to `uri`'s photo decoded for `pixels` pixels: the server's thumbnail at the bucket that holds it, and the
    /// original only when the server has none (a 404, a refusal, bytes it cannot draw). A picture of `uri` the window has
    /// shown at any size is handed to `deliver` before this returns, so the view's first frame holds it; the thumbnail
    /// sharpens it.
    package func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        lastToken &+= 1
        let token = MediaInterestToken(value: lastToken)
        if let shown = kept.picture(of: uri) {
            deliver(shown)
        }
        guard let target = try? TargetPixels(max(pixels, 1)) else {
            return token
        }
        let requests = Self.sources(of: uri, target: target)
        guard !requests.isEmpty else {
            return token
        }
        subscriptions[token] = .pending
        let repository = repository
        let consumer = consumer
        tasks.spawn { [weak self] in
            for (index, request) in requests.enumerated() {
                let subscription = await repository.subscribe(request, for: consumer)
                guard self?.activate(subscription, for: token) == true else {
                    await repository.release(subscription)
                    return
                }
                var handOver = false
                reading: for await state in subscription.states {
                    switch state {
                    case .ready(.still(let decoded)):
                        self?.kept.keep(decoded.image, for: uri)
                        deliver(decoded.image)
                    case .ready(.animated(let animation)):
                        self?.kept.keep(animation.first.image, for: uri)
                        deliver(animation.first.image)
                    case .failed(_, .onUserAction) where index < requests.count - 1:
                        // The server has no thumbnail it will give: the original is asked for instead, at once.
                        handOver = true
                        break reading
                    case .failed, .ready(.file), .idle, .queued, .downloading, .verifying, .decoding:
                        break
                    }
                }
                // The read ended: the source handed over, the token was released (this second release does nothing),
                // or the source went and cancelled the task, and nothing else gives the subscription back.
                await repository.release(subscription)
                guard handOver, self?.handOver(token) == true else {
                    return
                }
            }
        }
        return token
    }

    /// The requests of `uri`'s photo at `target`, in the order they are tried: the server's scaled thumbnail whose
    /// height holds the target (a square avatar scales to the bucket's height), then the original.
    static func sources(of uri: MxcUri, target: TargetPixels) -> [MediaRequest] {
        let bucket = [ThumbnailBucket.scale320x240, .scale640x480].first { Int($0.height) >= target.value } ?? .scale800x600
        return [MediaVariant.serverThumbnail(bucket, .still), .original].compactMap { variant in
            guard let key = try? MediaResourceKey(source: .plain(uri), variant: variant) else {
                return nil
            }
            return MediaRequest(key: key, role: .avatar, target: .image(target), priority: .visible, demand: .automatic)
        }
    }

    /// Makes `token` wait for its next source; false when it was released meanwhile.
    private func handOver(_ token: MediaInterestToken) -> Bool {
        guard case .active = subscriptions[token] else {
            return false
        }
        subscriptions[token] = .pending
        return true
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

/// A subscription as the source holds it.
nonisolated private enum ProfilePhotoSlot {
    /// Asked for; the repository has not answered.
    case pending
    /// Active.
    case active(MediaSubscription)
}
