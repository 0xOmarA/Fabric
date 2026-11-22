package import FabricCore
package import Foundation

/// What was and was not searched (C4 to C10), as facts: the results page's own input, which the coverage part
/// (`search-coverage`) supplies; the page writes the words of DESIGN.md 3.6.3's table from them, joined with the
/// page's ranking bound (R11, O9).
nonisolated package struct SearchCoverageFacts: Sendable, Hashable {
    /// History not yet on this Mac: the oldest message held in the least-covered conversation.
    package var downloading: SearchShortHistory?
    /// Messages waiting for keys.
    package var waitingForKeys: SearchUnreadMessages?
    /// Messages that will never be readable.
    package var neverReadable: SearchUnreadMessages?
    /// The share of messages searchable while the index is being prepared, 0 to 99.
    package var indexingPercent: Int?
    /// The server search of unencrypted history.
    package var server: SearchServerCoverage
    /// Every incomplete conversation of the scope, complete (C4).
    package var incomplete: [SearchIncompleteConversation]

    /// Everything in scope searched.
    package static let complete = SearchCoverageFacts()

    /// The empty message must acknowledge that part of the requested history was outside the search.
    package var isPartial: Bool {
        downloading != nil || waitingForKeys != nil || neverReadable != nil || indexingPercent != nil || !incomplete.isEmpty || server != .notNeeded
    }

    /// Facts of these parts.
    package init(
        downloading: SearchShortHistory? = nil, waitingForKeys: SearchUnreadMessages? = nil, neverReadable: SearchUnreadMessages? = nil,
        indexingPercent: Int? = nil, server: SearchServerCoverage = .notNeeded, incomplete: [SearchIncompleteConversation] = []
    ) {
        self.downloading = downloading
        self.waitingForKeys = waitingForKeys
        self.neverReadable = neverReadable
        self.indexingPercent = indexingPercent
        self.server = server
        self.incomplete = incomplete
    }
}

/// History still downloading: searched back to `oldest` in `conversations` conversations.
nonisolated package struct SearchShortHistory: Sendable, Hashable {
    /// The oldest message held in the least-covered conversation (C6).
    package let oldest: Date
    /// How many conversations are short.
    package let conversations: Int

    /// Facts of these parts.
    package init(oldest: Date, conversations: Int) {
        self.oldest = oldest
        self.conversations = conversations
    }
}

/// Messages not searched because they cannot be read.
nonisolated package struct SearchUnreadMessages: Sendable, Hashable {
    /// How many messages.
    package let messages: Int
    /// In how many conversations.
    package let conversations: Int

    /// Facts of these parts.
    package init(messages: Int, conversations: Int) {
        self.messages = messages
        self.conversations = conversations
    }
}

/// The server search of unencrypted history (C2, O3), named by the account's server.
nonisolated package enum SearchServerCoverage: Sendable, Hashable {
    /// Nothing in scope needs it, or it finished.
    case notNeeded
    /// Running now.
    case searching(server: String)
    /// Failed; Try Again asks once more.
    case failed(server: String)
    /// Offline with unencrypted gaps.
    case offline(server: String)
    /// The server does not search: messages before `before` in `conversations` conversations were not searched.
    case unsupported(server: String, before: Date, conversations: Int)
}

/// An incomplete conversation and its limit (C4).
nonisolated package struct SearchIncompleteConversation: Sendable, Hashable {
    /// The room.
    package let room: RoomId
    /// Its name.
    package let name: String
    /// Its limit.
    package let limit: SearchCoverageLimit

    /// A conversation `name` short by `limit`.
    package init(room: RoomId, name: String, limit: SearchCoverageLimit) {
        self.room = room
        self.name = name
        self.limit = limit
    }
}

/// Why a conversation's search is incomplete (C4).
nonisolated package enum SearchCoverageLimit: Sendable, Hashable {
    /// "Searched back to 12 March 2024".
    case searchedBack(to: Date)
    /// "History not downloaded".
    case notDownloaded
    /// "12 messages can't be read yet".
    case waitingForKeys(messages: Int)
}

/// A correction of a typing mistake as the page shows it (T4, T5), decided by the page from the source's corrections.
nonisolated package enum SearchPageCorrection: Sendable, Hashable {
    /// Nothing found as typed: these are the corrected query's results (T4), with a way back to `typed`.
    case showingInstead(corrected: String, typed: String)
    /// A few found: "Did you mean …?" (T5), whose word runs `suggested`.
    case didYouMean(word: String, suggested: String)
}
