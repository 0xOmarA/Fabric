package import FabricRuntime
package import FabricStore

/// Where the Mentions list asks the server for its older mentions (DESIGN.md 3.5.6; spec `push.md` "Listing
/// Notifications"): the account's `OlderMentionsLoader` while this process owns the account. Each page commits its
/// events and their highlight records, and the list's live query shows them; the call itself only says how the request
/// ended.
nonisolated package protocol OlderMentionsRequesting: Sendable {
    /// Fetches and stores the page of the server's mentions at `token` (the newest when absent).
    func olderMentions(from token: String?) async -> OlderMentionsResult
}

/// How one request for the server's mentions ended.
nonisolated package enum OlderMentionsResult: Sendable, Equatable {
    /// The page was stored.
    case stored(OlderMentionsPage)
    /// Another process owns the account (or the lease is ending): pages are owner work, so nothing was asked.
    case notOwned
    /// The request or its commit failed.
    case failed(OlderMentionsFailure)
}

/// What the list knows of the server's mentions older than those it shows: the line at its end says it, so a short
/// list never looks final while the server may hold more (DESIGN.md 3.5.6).
nonisolated package enum OlderMentions: Sendable, Equatable {
    /// Not asked yet: the server may hold mentions from before this device recorded any.
    case notAsked
    /// A page is being fetched.
    case loading
    /// The server holds more, from this token.
    case more(String)
    /// The server listed every mention it keeps.
    case none
    /// The server has no notifications list, so there is nothing older to load.
    case unsupported
    /// The last request failed or could not be made; asking again starts from where it stopped.
    case failed(resumeFrom: String?)

    /// Whether the last request failed.
    package var isFailed: Bool {
        if case .failed = self {
            return true
        }
        return false
    }

    /// Whether the list may have older mentions it does not show.
    package var mayHaveMore: Bool {
        switch self {
        case .notAsked, .loading, .more, .failed: true
        case .none, .unsupported: false
        }
    }
}

/// What one ask of the server's mentions ended with.
nonisolated package struct OlderMentionsBatch: Sendable {
    /// What the server may still hold.
    package let older: OlderMentions
    /// The commit of the last page that added a mention, which the rows must show before the list says `older`.
    package let shownAt: StoreVersion?
}

extension OlderMentionsRequesting {
    /// Fetches the server's mentions from `token`, page after page until a page adds a mention, the server has no more,
    /// `pageLimit` pages added nothing, or a request ends without a page; returns what the server may still hold,
    /// and the commit the rows must show first when the last page added a mention.
    package func fetchOlder(from token: String?, pageLimit: Int) async -> OlderMentionsBatch {
        var token = token
        for _ in 0..<pageLimit {
            if Task.isCancelled { break }
            switch await olderMentions(from: token) {
            case .stored(let page):
                let shownAt = page.added > 0 ? page.version : nil
                guard case .more(let next) = page.next else {
                    return OlderMentionsBatch(older: OlderMentions.none, shownAt: shownAt)
                }
                guard page.added == 0 else {
                    return OlderMentionsBatch(older: .more(next), shownAt: shownAt)
                }
                token = next
            case .failed(.unsupported):
                return OlderMentionsBatch(older: .unsupported, shownAt: nil)
            case .failed, .notOwned:
                return OlderMentionsBatch(older: .failed(resumeFrom: token), shownAt: nil)
            }
        }
        return OlderMentionsBatch(older: token.map(OlderMentions.more) ?? .notAsked, shownAt: nil)
    }
}
