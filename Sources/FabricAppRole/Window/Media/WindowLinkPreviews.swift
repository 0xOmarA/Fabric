package import AppKit
package import FabricMedia
package import FabricUI

/// The window timelines' source of link previews (ES 1.5.8): the window has one conversation timeline and one thread
/// timeline for every account it shows, so each ask goes to the shown account's media repository (FabricUI's
/// `RepositoryLinkPreviews`) as it was when the ask began; without an account shown, nothing is asked and nothing shows.
///
/// ```swift
/// let previews = WindowLinkPreviews()
/// let timeline = TimelineViewController(environment: TimelineEnvironment(..., previews: TimelineLinkPreviews(source: previews, ...)))
/// previews.use(session.linkPreviews)
/// ```
package final class WindowLinkPreviews: LinkPreviewSource {
    /// The shown account's source, once an account is shown.
    package private(set) var current: (any LinkPreviewSource)?

    /// A source with no account yet.
    package init() {}

    /// Sends later asks to `source` (the newly shown account's repository).
    package func use(_ source: any LinkPreviewSource) {
        current = source
    }

    /// The shown account's preview of `permit`'s link; nothing to show without an account.
    package func preview(_ permit: PreviewPermit) async -> LinkPreviewOutcome {
        guard let current else {
            return .unavailable(.empty)
        }
        return await current.preview(permit)
    }

    /// The shown account's decoded image of a preview; none without an account.
    package func image(of image: PreviewImage) async -> CGImage? {
        guard let current else {
            return nil
        }
        return await current.image(of: image)
    }
}
