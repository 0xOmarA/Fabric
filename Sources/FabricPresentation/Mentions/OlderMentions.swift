package import FabricRuntime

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
