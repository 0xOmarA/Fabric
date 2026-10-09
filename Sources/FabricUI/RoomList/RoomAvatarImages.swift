package import AppKit
internal import FabricAPI
package import FabricCore
package import FabricMedia
internal import FabricPresentation
internal import FabricProtocol

/// Where room rows get their avatar images (ES 1.8.4): a subscription per row to the account's media repository at the
/// list's crop size, released when the row is reused for another room.
@MainActor
package protocol RoomAvatarImages: AnyObject {
    /// Subscribes to the avatar `uri` decoded for `pixels` pixels and delivers each image; the token releases it.
    func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken
    /// Releases the subscription of `token`.
    func release(_ token: MediaInterestToken)
}

/// The media repository as the room list's avatar source: the server's `crop32` or `crop96` thumbnail of the avatar
/// (cached in the avatars pool, available offline once fetched), decoded at the row's size, downloaded without the user
/// asking (avatars are small, MEDIA-05).
///
/// ```swift
/// let avatars = RepositoryRoomAvatars(repository: surface.media.repository)
/// let list = RoomListViewController(environment: RoomListEnvironment(..., avatars: avatars, ...))
/// ```
package final class RepositoryRoomAvatars: RoomAvatarImages {
    /// The repository.
    private let repository: MediaRepository
    /// The consumer subscriptions are counted for.
    private let consumer = MediaConsumer()
    /// The reading tasks.
    private let tasks = ModelTasks()
    /// The subscriptions per token.
    private var subscriptions: [MediaInterestToken: AvatarSlot] = [:]
    /// The number of the last token.
    private var lastToken: UInt64 = 0
    /// Counts for tests and diagnostics.
    package private(set) var statistics = RoomAvatarStatistics()

    /// A source over `repository`.
    package init(repository: MediaRepository) {
        self.repository = repository
    }

    /// Subscribes to the avatar `uri` at the crop bucket that fits `pixels`.
    package func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        lastToken &+= 1
        let token = MediaInterestToken(value: lastToken)
        guard let target = try? TargetPixels(max(pixels, 1)),
            let key = try? MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(ThumbnailBucket.fitting(target, role: .avatar), .still))
        else {
            return token
        }
        let request = MediaRequest(key: key, role: .avatar, target: .image(target), priority: .visible, demand: .automatic)
        subscriptions[token] = .pending
        statistics.subscribed += 1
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
                    self.statistics.delivered += 1
                    deliver(decoded.image)
                }
            }
        }
        return token
    }

    /// Releases the subscription of `token`.
    package func release(_ token: MediaInterestToken) {
        guard let slot = subscriptions.removeValue(forKey: token) else {
            return
        }
        statistics.released += 1
        guard case .active(let subscription) = slot else {
            return
        }
        let repository = repository
        tasks.spawn {
            await repository.release(subscription)
        }
    }
}

/// A subscription as the source holds it.
nonisolated private enum AvatarSlot {
    /// Asked for; the repository has not answered.
    case pending
    /// Active.
    case active(MediaSubscription)
}

/// Counts of the room list's avatar subscriptions.
nonisolated package struct RoomAvatarStatistics: Sendable, Equatable {
    /// Avatars asked for.
    package var subscribed = 0
    /// Images delivered.
    package var delivered = 0
    /// Subscriptions released.
    package var released = 0
}
