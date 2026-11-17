package import AppKit
package import FabricCore

/// The people's pictures an account's window has shown, kept on the main actor so a view that shows the same person
/// again draws their picture in its first frame (R15; DESIGN.md C28): the conversation's avatar sources keep each
/// picture they hand out here, and the profile card, the profile panel and the room preview draw the kept one at once,
/// then the sharper size when it arrives.
///
/// One picture per address, the largest decoded so far, and at most `limit` addresses, the least recently shown going
/// first: a few hundred small decoded images, a few megabytes. It lives with the account's window session and goes
/// with it.
///
/// ```swift
/// let kept = KeptPictures()
/// let avatars = RepositoryRoomAvatars(repository: repository, kept: kept)
/// if let image = kept.picture(of: uri) { card.show(photo: image) }
/// ```
@MainActor
package final class KeptPictures {
    /// The most addresses kept.
    package static let limit = 512

    /// The picture of each address and its width in pixels.
    private var pictures: [MxcUri: CGImage] = [:]
    /// The addresses, least recently shown first.
    private var order: [MxcUri] = []

    /// Nothing kept.
    package init() {}

    /// The picture kept for `uri`, the largest shown so far.
    package func picture(of uri: MxcUri) -> CGImage? {
        pictures[uri]
    }

    /// Keeps `image` for `uri` unless a larger one is kept.
    package func keep(_ image: CGImage, for uri: MxcUri) {
        if let kept = pictures[uri], kept.width > image.width {
            touch(uri)
            return
        }
        pictures[uri] = image
        touch(uri)
        while order.count > Self.limit {
            pictures[order.removeFirst()] = nil
        }
    }

    /// How many addresses are kept (tests).
    package var count: Int {
        pictures.count
    }

    /// Moves `uri` to the most recently shown end.
    private func touch(_ uri: MxcUri) {
        order.removeAll { $0 == uri }
        order.append(uri)
    }
}
