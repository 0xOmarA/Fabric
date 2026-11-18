package import FabricCore
package import FabricSearch
package import FabricStore
package import FabricSync

/// Everything `search_messages` reads (agent access 15.17), for one account.
///
/// Message search itself goes through the search seam (`MessageSearchPaging`, `docs/research/search-spec-proposal.md#the-search-engine-contract`), with
/// whichever engine answers behind it; the grant's conversations go into each request, so neither engine pages or
/// counts a hidden conversation. The rest is what the seam leaves to the tool (the seam's section 1): the
/// conversations the grant shows, with their names, encryption, link servers and how far back this Mac holds them; the
/// people and conversation directories behind the query language's names; the messages as `read_messages` assembles
/// them and their context; and the server search of DC 14.9, which stays on its own path. The tool checks every room
/// it returns once more through the grant's resolver.
///
/// Nothing here marks anything read, sends a receipt, joins, or asks for a key: every member reads what this Mac holds,
/// except `searchServer`, which sends the query to the user's server for the unencrypted conversations it names.
package protocol MessageSearchSource: Sendable {
    /// The present and the person's time zone and names, for reading dates (Q12).
    func dates() async -> QueryDateContext
    /// The people and conversation directories, showing only the conversations `conversations` shows; a person who is
    /// in none of them is not found, decided from what this Mac holds (programs review, row 8).
    func resolver(conversations: SearchConversations) -> any SearchValueResolver
    /// The conversations the account is in or has left, split into those `rooms` shows, with their facts, and those it
    /// hides, which are only counted.
    func conversations(rooms: GrantRoomFilter) async throws(MessageSearchFailure) -> SearchConversations
    /// The account's message search through the seam: its pages and counts.
    func pager() -> any MessageSearchPaging
    /// The best correction of each of `words` that this account's messages hold (T1, T2, the seam's
    /// `corrections(of:visible:)`), among the `visible` conversations, in the order of `words`; a word with none is
    /// left out. Which words are asked (T1, T8) is spelling help's; when one is offered (T4) is the tool's.
    func corrections(of words: [String], visible: SearchVisibility) async -> [WordCorrection]
    /// The messages `events` of `room` as `read_messages` shows them, in no particular order; an event the store no
    /// longer shows as a message (redacted, or evicted) is absent.
    func messages(_ events: [EventId], in room: VisibleRoom) async throws(MessageSearchFailure) -> [ConversationMessage]
    /// Up to `count` messages before and after `event` in `room`, from `thread` when the message is in one.
    func context(of event: EventId, thread: EventId?, in room: VisibleRoom, count: Int) async throws(MessageSearchFailure) -> SearchContext
    /// Asks the user's server for `query` in `rooms` (each unencrypted, its older history not on this Mac): the answer,
    /// once its hits are stored and indexed, so the pages read after it rank them with the rest (C2).
    func searchServer(_ query: StructuredQuery, rooms: [RoomId]) async -> ServerSearchAnswer
}

/// The account's conversations under one grant.
package struct SearchConversations: Sendable, Equatable {
    /// The conversations the grant shows, joined or left, with their facts.
    package let shown: [RoomId: ConversationFacts]
    /// The conversations the grant hides: counted in scope, never named or searched.
    package let hidden: Set<RoomId>

    /// Conversations from their parts.
    package init(shown: [RoomId: ConversationFacts], hidden: Set<RoomId>) {
        self.shown = shown
        self.hidden = hidden
    }

    /// What the search requests carry: every conversation when none is hidden, otherwise exactly those shown.
    package var visibility: SearchVisibility {
        hidden.isEmpty ? .everything : .only(Set(shown.keys))
    }

    /// How many conversations of `scope` the grant hides.
    package func hiddenCount(in scope: SearchScope) -> Int64 {
        switch scope {
        case .account: Int64(hidden.count)
        case .rooms(let rooms): Int64(hidden.intersection(rooms.rooms).count)
        }
    }
}

/// What the tool knows of one conversation the grant shows, beside what the engine answers.
package struct ConversationFacts: Sendable, Equatable {
    /// Its name as the sidebar shows it.
    package let name: UserText
    /// Whether it is encrypted: the server is never asked about it (C3).
    package let encrypted: Bool
    /// The servers a link to one of its messages routes through (`PermalinkServers`).
    package let via: [ServerName]
    /// How far back this Mac holds it (search coverage 2.4, `SearchedHistory`); nil when unknown.
    package let reach: SearchedHistory?

    /// Facts from their parts.
    package init(name: UserText, encrypted: Bool, via: [ServerName], reach: SearchedHistory?) {
        self.name = name
        self.encrypted = encrypted
        self.via = via
        self.reach = reach
    }

    /// Whether its older history is not all on this Mac.
    package var hasGap: Bool {
        switch reach {
        case .all, nil: false
        case .back, .notDownloaded, .nothing: true
        }
    }
}

/// One word of a query and the word that replaces it (T4: "Showing results for seach → search").
package struct WordCorrection: Sendable, Hashable {
    /// The word as typed.
    package let from: String
    /// The word the index holds.
    package let to: String

    /// A correction.
    package init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

/// The messages around a hit, oldest first on each side.
package struct SearchContext: Sendable, Hashable {
    /// Messages before it.
    package let before: [ConversationMessage]
    /// Messages after it.
    package let after: [ConversationMessage]

    /// Context from its parts.
    package init(before: [ConversationMessage], after: [ConversationMessage]) {
        self.before = before
        self.after = after
    }
}

/// How a server search answered (C2).
package enum ServerSearchAnswer: Sendable, Hashable {
    /// The server answered; its hits are indexed.
    case searched
    /// The server failed.
    case failed
    /// This Mac is offline.
    case offline
    /// The server does not search.
    case unsupported
}

/// Why the tool's own reads cannot answer: the store cannot be read now (`search_unavailable`).
package enum MessageSearchFailure: Error, Sendable, Hashable {
    /// Nothing can be read now.
    case unavailable
}
