package import AppKit
package import FabricCore
package import FabricUI

/// The window timelines' source of people's pictures (DESIGN.md C28): the window has one conversation timeline and one
/// thread card for every account it shows, so their subscriptions go to the shown account's avatar source (the same
/// `RepositoryRoomAvatars` the sidebar and the header read), and a token is always released to the source that issued
/// it, even after the window switched to another account.
///
/// ```swift
/// let photos = WindowPeoplePhotos()
/// let timeline = TimelineViewController(environment: TimelineEnvironment(..., people: TimelinePeoplePhotos(source: photos)))
/// photos.use(session.avatars)
/// ```
package final class WindowPeoplePhotos: RoomAvatarImages {
    /// The shown account's source, once an account is shown.
    package private(set) var current: (any RoomAvatarImages)?
    /// The source and token each of this source's tokens stands for.
    private var issued: [MediaInterestToken: IssuedPhoto] = [:]
    /// The number of the last token.
    private var lastToken: UInt64 = 0

    /// A source with no account yet: the timelines ask for nothing until one is shown.
    package init() {}

    /// The active account's already decoded picture.
    package func keptPhoto(_ uri: MxcUri) -> CGImage? {
        current?.keptPhoto(uri)
    }

    /// Sends later subscriptions to `source` (the newly shown account's avatars).
    package func use(_ source: any RoomAvatarImages) {
        current = source
    }

    /// Subscribes `uri` with the shown account's source; without an account the token stands for nothing.
    package func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        lastToken &+= 1
        let token = MediaInterestToken(value: lastToken)
        guard let current else {
            return token
        }
        issued[token] = IssuedPhoto(source: current, token: current.subscribe(uri, pixels: pixels, deliver: deliver))
        return token
    }

    /// `source`'s account left (signed out or removed): later requests go nowhere until another account is shown, and
    /// every one still registered with `source` is released there, so the window keeps nothing of the departed account's
    /// media repository (its cache, its index and its store's readers).
    package func leave(_ source: any RoomAvatarImages) {
        if let current, current as AnyObject === source as AnyObject {
            self.current = nil
        }
        for (token, photo) in issued where photo.source as AnyObject === source as AnyObject {
            issued[token] = nil
            photo.source.release(photo.token)
        }
    }

    /// Releases `token` with the source that issued it.
    package func release(_ token: MediaInterestToken) {
        guard let photo = issued.removeValue(forKey: token) else {
            return
        }
        photo.source.release(photo.token)
    }

    /// The subscriptions registered and not yet released.
    package var held: Int {
        issued.count
    }
}

/// One picture subscription of the window: the source it went to and that source's token.
private struct IssuedPhoto {
    /// The source.
    let source: any RoomAvatarImages
    /// Its token.
    let token: MediaInterestToken
}
