package import AppKit
internal import FabricAPI
package import FabricCore
package import FabricMedia
internal import FabricPresentation

/// Where the profile panel's and the person page's photo comes from (DESIGN.md 3.13.3: the person's avatar at full
/// resolution, the monogram only without one): the avatar's original image from the account's media repository, decoded
/// at the photo's pixel size and cached in the avatars pool, downloaded without the user asking as every avatar is
/// (MEDIA-05). The room list's crops (`RepositoryRoomAvatars`) are 96 pixels at most, soft at 240 pt.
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

    /// Subscribes to the original image of `uri`, decoded for `pixels` pixels. A picture of `uri` the window has shown at
    /// any size is handed to `deliver` before this returns, so the view's first frame holds it; the original follows.
    package func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        lastToken &+= 1
        let token = MediaInterestToken(value: lastToken)
        if let shown = kept.picture(of: uri) {
            deliver(shown)
        }
        guard let target = try? TargetPixels(max(pixels, 1)), let key = try? MediaResourceKey(source: .plain(uri), variant: .original) else {
            return token
        }
        let request = MediaRequest(key: key, role: .avatar, target: .image(target), priority: .visible, demand: .automatic)
        subscriptions[token] = .pending
        let repository = repository
        let consumer = consumer
        tasks.spawn { [weak self] in
            let subscription = await repository.subscribe(request, for: consumer)
            if self?.activate(subscription, for: token) == true {
                for await state in subscription.states {
                    if case .ready(.still(let decoded)) = state {
                        self?.kept.keep(decoded.image, for: uri)
                        deliver(decoded.image)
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

/// A subscription as the source holds it.
nonisolated private enum ProfilePhotoSlot {
    /// Asked for; the repository has not answered.
    case pending
    /// Active.
    case active(MediaSubscription)
}
