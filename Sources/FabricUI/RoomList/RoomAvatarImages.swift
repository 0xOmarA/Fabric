package import AppKit
package import FabricComponents
internal import FabricAPI
package import FabricCore
package import FabricMedia
internal import FabricPresentation
internal import FabricProtocol
package import FabricStore

/// Where room rows get their avatar images (ES 1.8.4): a subscription per row to the account's media repository at the
/// list's crop size, released when the row is reused for another room.
@MainActor
package protocol RoomAvatarImages: PersonPictureSource {
    /// Subscribes to the avatar `uri` decoded for `pixels` pixels and delivers each image; the token releases it.
    func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken
    /// Releases the subscription of `token`.
    func release(_ token: MediaInterestToken)
    /// The picture already decoded for this account, if kept.
    func keptPhoto(_ uri: MxcUri) -> CGImage?
    /// A member picture read from this account's local store.
    func photoAddress(of user: UserId, in room: RoomId?) async -> MxcUri?
}

extension RoomAvatarImages {
    /// A source can deliver photos without keeping previously delivered copies.
    package func keptPhoto(_ uri: MxcUri) -> CGImage? { nil }

    /// Adapts a photo-only source to the component's observation. A source that reports errors can override this.
    package func requestPicture(_ uri: MxcUri, pixels: Int, deliver: @escaping (PersonPictureDelivery) -> Void) -> () -> Void {
        let token = subscribe(uri, pixels: pixels) { deliver(.ready($0)) }
        return { [weak self] in self?.release(token) }
    }

    /// Adapts the local member read to a cancellable operation. The component owns when the result is valid.
    package func lookupPicture(_ user: UserId, in room: RoomId?, deliver: @escaping (MxcUri?) -> Void) -> () -> Void {
        let tasks = ModelTasks()
        tasks.spawn { [weak self] in
            let address = await self?.photoAddress(of: user, in: room)
            if !Task.isCancelled {
                deliver(address)
            }
        }
        return { tasks.cancelAll() }
    }

    /// A source without member records needs the caller to supply the address.
    package func photoAddress(of user: UserId, in room: RoomId?) async -> MxcUri? { nil }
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
    /// The account's local member records, when the row has a user ID alone.
    private let readers: (any SnapshotReading)?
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
    package init(repository: any MediaFiles, kept: KeptPictures = KeptPictures(), readers: (any SnapshotReading)? = nil) {
        self.repository = repository
        self.kept = kept
        self.readers = readers
    }

    /// Returns a picture already shown by this account.
    package func keptPhoto(_ uri: MxcUri) -> CGImage? {
        kept.picture(of: uri)
    }

    /// Reads the same member picture as the profile card, from a snapshot of this account's store.
    package func photoAddress(of user: UserId, in room: RoomId?) async -> MxcUri? {
        guard let readers else {
            return nil
        }
        return try? await readers.read { snapshot throws(StoreFailure) in
            try StoredMemberNames.shown(of: user, in: room, snapshot: snapshot).photo.uri
        }.value
    }

    /// Subscribes a legacy room tile to the decoded photo.
    package func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        observe(uri, pixels: pixels) { if case .ready(let image) = $0 { deliver(image) } }
    }

    /// Delivers ready and failed states to the person picture, with cancellation scoped to this observation.
    package func requestPicture(_ uri: MxcUri, pixels: Int, deliver: @escaping (PersonPictureDelivery) -> Void) -> () -> Void {
        let token = observe(uri, pixels: pixels, deliver: deliver)
        return { [weak self] in self?.release(token) }
    }

    /// Requests the avatar at the crop bucket that fits `pixels`.
    private func observe(_ uri: MxcUri, pixels: Int, deliver: @escaping (PersonPictureDelivery) -> Void) -> MediaInterestToken {
        lastToken &+= 1
        let token = MediaInterestToken(value: lastToken)
        guard let target = try? TargetPixels(max(pixels, 1)),
            let key = try? MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(ThumbnailBucket.fitting(target, role: .avatar), .still))
        else {
            deliver(.failed)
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
                    guard self?.subscriptions[token] != nil else {
                        break
                    }
                    switch state {
                    case .ready(.still(let decoded)):
                        self?.statistics.delivered += 1
                        self?.kept.keep(decoded.image, for: uri)
                        deliver(.ready(decoded.image))
                    case .failed:
                        deliver(.failed)
                    default:
                        break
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
