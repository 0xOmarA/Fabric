package import FabricAPI
package import FabricPresentation
package import FabricUI

/// The window timeline's media interest source (ES 1.5.2, 1.8.5): the window has one timeline for every account it
/// shows, so its interest goes to the shown account's media repository (FabricUI's `RepositoryMediaInterest`), and a
/// token is always released where it was registered, even after the window switched to another account.
///
/// ```swift
/// let media = WindowMediaInterest()
/// let timeline = TimelineViewController(environment: TimelineEnvironment(..., media: TimelineMediaInterest(source: media), ...))
/// media.use(RepositoryMediaInterest(repository: surface.media.repository, scale: 2))
/// ```
package final class WindowMediaInterest: MediaInterestSource {
    /// The shown account's source, once an account is shown.
    package private(set) var current: (any MediaInterestSource)?
    package var uploadPictures: KeptPictures? { current?.uploadPictures }
    /// The source and token each of this source's tokens stands for.
    private var issued: [MediaInterestToken: IssuedInterest] = [:]
    /// The number of the last token.
    private var lastToken: UInt64 = 0
    /// Counts for tests and diagnostics.
    package private(set) var statistics = WindowMediaStatistics()

    /// A source with no account yet: rows ask for nothing until one is shown.
    package init() {}

    /// Sends later interest to `source` (the newly shown account's repository).
    package func use(_ source: any MediaInterestSource) {
        current = source
    }

    /// Registers `media` with the shown account's source; without an account the token stands for nothing.
    package func subscribe(_ media: MediaItem, priority: RequestPriority, deliver: @escaping (MediaTileState) -> Void) -> MediaInterestToken {
        lastToken &+= 1
        let token = MediaInterestToken(value: lastToken)
        guard let current else {
            return token
        }
        issued[token] = IssuedInterest(source: current, token: current.subscribe(media, priority: priority, deliver: deliver))
        statistics.subscribed += 1
        return token
    }

    /// `source`'s account left (signed out or removed): later requests go nowhere until another account is shown, and
    /// every one still registered with `source` is released there, so the window keeps nothing of the departed account's
    /// media repository (its cache, its index and its store's readers).
    package func leave(_ source: any MediaInterestSource) {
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
        statistics.released += 1
    }

    /// The shown account's kept picture for `media`, if any.
    package func keptTile(for media: MediaItem) -> MediaTileState? {
        current?.keptTile(for: media)
    }

    package func becameVisible(_ token: MediaInterestToken) {
        guard let interest = issued[token] else { return }
        interest.source.becameVisible(interest.token)
    }

    /// Passes the person's Try Again or Load to the source that issued `token`.
    package func retry(_ token: MediaInterestToken) {
        guard let interest = issued[token] else {
            return
        }
        interest.source.retry(interest.token)
    }

    /// The interests registered and not yet released.
    package var held: Int {
        issued.count
    }
}

/// One interest of the window: the source it went to and that source's token.
private struct IssuedInterest {
    let source: any MediaInterestSource
    let token: MediaInterestToken
}

/// Counts of the window's media interest.
nonisolated package struct WindowMediaStatistics: Sendable, Equatable {
    /// Interests registered with an account's source.
    package var subscribed = 0
    /// Interests released.
    package var released = 0
}
