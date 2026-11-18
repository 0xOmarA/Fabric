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
/// A reading task holds the source only while it records its subscription or counts a delivery, never across the read
/// (C77, CR-W13-170): a task that held it there would keep the source, and so itself, alive after the session that owned
/// it let go. Once the owners let go, the source goes, its tasks are cancelled with it, and each gives its subscription
/// back to the repository before it ends.
///
/// ```swift
/// let avatars = RepositoryRoomAvatars(repository: surface.media.repository)
/// let list = RoomListViewController(environment: RoomListEnvironment(..., avatars: avatars, ...))
/// ```
package final class RepositoryRoomAvatars: RoomAvatarImages {
    /// The account's media repository (a counting wrapper in tests).
    private let repository: any MediaFiles
    /// The pictures the account's window has shown: each one this source hands out is kept there.
    private let kept: KeptPictures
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

    /// A source over `repository`, keeping what it hands out in `kept`.
    package init(repository: any MediaFiles, kept: KeptPictures = KeptPictures()) {
        self.repository = repository
        self.kept = kept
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
            if self?.activate(subscription, for: token) == true {
                for await state in subscription.states {
                    if case .ready(.still(let decoded)) = state {
                        self?.statistics.delivered += 1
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
