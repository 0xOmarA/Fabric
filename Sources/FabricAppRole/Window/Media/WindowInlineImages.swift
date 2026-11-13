package import AppKit
package import FabricTextLayout
package import FabricUI

/// The window timeline's source of inline pictures and custom emotes (ES 1.7.4, 1.8.5): the window has one timeline for
/// every account it shows, so its interest goes to the shown account's media repository (FabricUI's
/// `RepositoryInlineImages`), and a token is always released where it was registered, even after the window switched
/// to another account.
///
/// ```swift
/// let images = WindowInlineImages()
/// let timeline = TimelineViewController(environment: TimelineEnvironment(..., inlineImages: TimelineInlineImages(source: images, scale: 2), ...))
/// images.use(RepositoryInlineImages(repository: surface.media.repository))
/// ```
package final class WindowInlineImages: InlineImageSource {
    /// The shown account's source, once an account is shown.
    package private(set) var current: (any InlineImageSource)?
    /// The source and token each of this source's tokens stands for.
    private var issued: [MediaInterestToken: IssuedInlineImage] = [:]
    /// The number of the last token.
    private var lastToken: UInt64 = 0

    /// A source with no account yet: text asks for nothing until one is shown.
    package init() {}

    /// Sends later interest to `source` (the newly shown account's repository).
    package func use(_ source: any InlineImageSource) {
        current = source
    }

    /// Registers `image` with the shown account's source; without an account the token stands for nothing.
    package func subscribe(_ image: InlineImage, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        lastToken &+= 1
        let token = MediaInterestToken(value: lastToken)
        guard let current else {
            return token
        }
        issued[token] = IssuedInlineImage(source: current, token: current.subscribe(image, pixels: pixels, deliver: deliver))
        return token
    }

    /// `source`'s account left (signed out or removed): later requests go nowhere until another account is shown, and
    /// every one still registered with `source` is released there, so the window keeps nothing of the departed account's
    /// media repository (its cache, its index and its store's readers).
    package func leave(_ source: any InlineImageSource) {
        if let current, current as AnyObject === source as AnyObject {
            self.current = nil
        }
        for (token, interest) in issued where interest.source as AnyObject === source as AnyObject {
            issued[token] = nil
            interest.source.release(interest.token)
        }
    }

    /// Releases `token` with the source that issued it.
    package func release(_ token: MediaInterestToken) {
        guard let interest = issued.removeValue(forKey: token) else {
            return
        }
        interest.source.release(interest.token)
    }

    /// The interests registered and not yet released.
    package var held: Int {
        issued.count
    }
}

/// One inline image interest of the window: the source it went to and that source's token.
private struct IssuedInlineImage {
    /// The source.
    let source: any InlineImageSource
    /// Its token.
    let token: MediaInterestToken
}
