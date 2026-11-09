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
/// ```swift
/// let photos = ProfilePhotoImages(repository: surface.media.repository)
/// let token = photos.subscribe(uri, pixels: 480) { image in panel.show(content.with(photo: image)) }
/// ```
package final class ProfilePhotoImages: RoomAvatarImages {
    /// The repository.
    private let repository: MediaRepository
    /// The consumer subscriptions are counted for.
    private let consumer = MediaConsumer()
    /// The reading tasks.
    private let tasks = ModelTasks()
    /// The subscriptions per token.
    private var subscriptions: [MediaInterestToken: ProfilePhotoSlot] = [:]
    /// The number of the last token.
    private var lastToken: UInt64 = 0

    /// A source over `repository`.
    package init(repository: MediaRepository) {
        self.repository = repository
    }

    /// The subscriptions held and not released (tests and diagnostics).
    package var openSubscriptions: Int {
        subscriptions.count
    }

    /// Subscribes to the original image of `uri`, decoded for `pixels` pixels.
    package func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        lastToken &+= 1
        let token = MediaInterestToken(value: lastToken)
        guard let target = try? TargetPixels(max(pixels, 1)), let key = try? MediaResourceKey(source: .plain(uri), variant: .original) else {
            return token
        }
        let request = MediaRequest(key: key, role: .avatar, target: .image(target), priority: .visible, demand: .automatic)
        subscriptions[token] = .pending
        let repository = repository
        let consumer = consumer
        tasks.spawn { [weak self] in
            let subscription = await repository.subscribe(request, for: consumer)
            guard let self, case .pending = self.subscriptions[token] else {
                await repository.release(subscription)
                return
            }
            self.subscriptions[token] = .active(subscription)
            for await state in subscription.states {
                if case .ready(.still(let decoded)) = state {
                    deliver(decoded.image)
                }
            }
        }
        return token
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
