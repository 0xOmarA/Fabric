package import FabricCore
package import FabricSearch
package import FabricStore
package import FabricSync

/// Everything `search_messages` reads (agent access 15.17), for one account: the engine's reader (search engine options
/// 4.7: one ranked page in one snapshot, the total, which matches were ranked), the coverage facts (search coverage 2.4,
/// 2.8), the people and conversation directories behind the query language's names (`SearchValueResolver`), the
/// messages as `read_messages` assembles them and their context, and the server search of DC 14.9.
///
/// Each of those lands on its own branch; until they do, this protocol is the tool's one way to them and the tests
/// give it a stand-in. Every read that can show a room takes the grant's room filter (4.10), and the tool checks every
/// room it returns once more through the grant's resolver, so a hidden conversation never shows even if a read below
/// it returns one.
///
/// Nothing here marks anything read, sends a receipt, joins, or asks for a key: every member reads what this Mac holds,
/// except `searchServer`, which sends the query to the user's server for the unencrypted conversations it names.
package protocol MessageSearchSource: Sendable {
    /// The present and the person's time zone and names, for reading dates (Q12).
    func dates() async -> QueryDateContext
    /// The people and conversation directories, showing only the conversations `rooms` lets the grant see.
    func resolver(rooms: GrantRoomFilter) -> any SearchValueResolver
    /// One page of `request` in its snapshot (a new snapshot when the request has none).
    func page(_ request: MessageSearchRequest) async throws(MessageSearchFailure) -> MessageSearchPage
    /// What was and was not searched in `scope`, among the conversations `rooms` lets the grant see, with the count of
    /// those it hides.
    func coverage(of scope: SearchScope, rooms: GrantRoomFilter) async throws(MessageSearchFailure) -> SearchCoverageFacts
    /// The messages `events` of `room` as `read_messages` shows them, in no particular order; an event the store no
    /// longer shows as a message (redacted since) is absent.
    func messages(_ events: [EventId], in room: VisibleRoom) async throws(MessageSearchFailure) -> [ConversationMessage]
    /// Up to `count` messages before and after `event` in `room`, from `thread` when the message is in one.
    func context(of event: EventId, thread: EventId?, in room: VisibleRoom, count: Int) async throws(MessageSearchFailure) -> SearchContext
    /// A correction of one word of `query` that this account's messages hold (T1, T2): asked only when the query as
    /// typed finds nothing (T4), among the conversations `rooms` shows; nil when there is none.
    func correction(of query: StructuredQuery, rooms: GrantRoomFilter) async -> QueryCorrection?
    /// Asks the user's server for `query` in `rooms` (each unencrypted, its older history not on this Mac): the answer,
    /// once its hits are stored and indexed, so the next page read ranks them with the rest (C2).
    func searchServer(_ query: StructuredQuery, rooms: [RoomId]) async -> ServerSearchAnswer
}

/// One page request to the engine's reader.
package struct MessageSearchRequest: Sendable, Equatable {
    /// The query.
    package let query: StructuredQuery
    /// The order.
    package let sort: SearchSort
    /// Which conversations the query keeps, before the grant's filter.
    package let scope: SearchScope
    /// Which conversations the grant shows (4.10).
    package let rooms: GrantRoomFilter
    /// The first page's snapshot, for every later page; nil on the first page.
    package let snapshot: SearchSnapshot?
    /// Where the page starts; nil for the first.
    package let after: SearchPagePosition?
    /// The most hits.
    package let pageSize: Int

    /// A request from its parts.
    package init(
        query: StructuredQuery, sort: SearchSort, scope: SearchScope, rooms: GrantRoomFilter, snapshot: SearchSnapshot?, after: SearchPagePosition?,
        pageSize: Int
    ) {
        self.query = query
        self.sort = sort
        self.scope = scope
        self.rooms = rooms
        self.snapshot = snapshot
        self.after = after
        self.pageSize = pageSize
    }
}

/// The moment of a first page (7.1, 15.17): later pages see the index as it was then, so they hold no repeats and no
/// gaps, and messages that arrived since wait for a new search.
package struct SearchSnapshot: Sendable, Hashable {
    /// The index's generation; a rebuild makes a new one, and a snapshot of an older one is `cursor_expired`.
    package let generation: Int64
    /// The newest document the first page could see, as the index orders documents.
    package let mark: Int64

    /// A snapshot from its parts.
    package init(generation: Int64, mark: Int64) {
        self.generation = generation
        self.mark = mark
    }
}

/// Where a page starts: after this hit (its score under Most Relevant, and its document key).
package struct SearchPagePosition: Sendable, Hashable {
    /// The hit's score; nil under Newest and Oldest.
    package let score: Double?
    /// The hit's document key.
    package let key: [UInt8]

    /// A position from its parts.
    package init(score: Double?, key: [UInt8]) {
        self.score = score
        self.key = key
    }
}

/// One word of a query and the word that replaces it (T4: "Showing results for seach → search").
package struct QueryCorrection: Sendable, Hashable {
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

/// One page as the reader answers it.
package struct MessageSearchPage: Sendable {
    /// The hits, in order.
    package let hits: [MessageSearchHit]
    /// The order the hits are in, which an engine that cannot rank answers differently from the order asked (today's
    /// index lists newest first whatever was asked).
    package let order: SearchSort
    /// Whether more hits follow the last one.
    package let more: Bool
    /// The snapshot the page was read in.
    package let snapshot: SearchSnapshot
    /// How many messages match in the whole snapshot.
    package let total: SearchTotal
    /// Which matches a Most Relevant page was ranked among (O9, R11).
    package let rankedAmongNewest: Int64?
    /// Counted work: the documents the reader read for this page (rule 5).
    package let documentsRead: Int64

    /// A page from its parts.
    package init(
        hits: [MessageSearchHit], order: SearchSort, more: Bool, snapshot: SearchSnapshot, total: SearchTotal, rankedAmongNewest: Int64?,
        documentsRead: Int64
    ) {
        self.hits = hits
        self.order = order
        self.more = more
        self.snapshot = snapshot
        self.total = total
        self.rankedAmongNewest = rankedAmongNewest
        self.documentsRead = documentsRead
    }
}

/// How many messages match.
package struct SearchTotal: Sendable, Hashable {
    /// The count.
    package let count: Int64
    /// False when counting stopped at its bound (1,000).
    package let exact: Bool

    /// A total from its parts.
    package init(count: Int64, exact: Bool) {
        self.count = count
        self.exact = exact
    }
}

/// One hit as the reader answers it.
package struct MessageSearchHit: Sendable, Hashable {
    /// The message.
    package let event: EventId
    /// Its conversation.
    package let room: RoomId
    /// The conversation's name as the sidebar shows it.
    package let roomName: UserText
    /// The thread it belongs to.
    package let threadRoot: EventId?
    /// Who sent it.
    package let sender: UserId
    /// When it was sent, in milliseconds since 1970 (the document key's time).
    package let at: Int64
    /// The text the index matched (`SearchRecord.text`).
    package let text: UserText
    /// The matched stretches of `text`, UTF-16 offsets, in text order.
    package let matches: [Range<Int>]
    /// The servers a link to the message routes through (`PermalinkServers`).
    package let via: [ServerName]
    /// The position just after this hit.
    package let position: SearchPagePosition

    /// A hit from its parts.
    package init(
        event: EventId, room: RoomId, roomName: UserText, threadRoot: EventId?, sender: UserId, at: Int64, text: UserText, matches: [Range<Int>],
        via: [ServerName], position: SearchPagePosition
    ) {
        self.event = event
        self.room = room
        self.roomName = roomName
        self.threadRoot = threadRoot
        self.sender = sender
        self.at = at
        self.text = text
        self.matches = matches
        self.via = via
        self.position = position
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

/// What was and was not searched (spec 4.2, search coverage 2.4).
package struct SearchCoverageFacts: Sendable, Hashable {
    /// The conversations in scope the grant shows.
    package let conversationsSearched: Int64
    /// Those of them whose search was not complete, in any order.
    package let incomplete: [ConversationCoverage]
    /// Conversations in scope the grant hides (4.10): counted, never named.
    package let excludedEncrypted: Int64

    /// Facts from their parts.
    package init(conversationsSearched: Int64, incomplete: [ConversationCoverage], excludedEncrypted: Int64) {
        self.conversationsSearched = conversationsSearched
        self.incomplete = incomplete
        self.excludedEncrypted = excludedEncrypted
    }
}

/// One conversation whose search was not complete.
package struct ConversationCoverage: Sendable, Hashable {
    /// The conversation.
    package let room: RoomId
    /// Its name as the sidebar shows it.
    package let name: UserText
    /// Whether it is encrypted: the server is never asked about it (C3).
    package let encrypted: Bool
    /// How much of its history this Mac holds.
    package let history: SearchHistoryReach
    /// The oldest message from which everything newer is held, in milliseconds since 1970.
    package let searchedBackTo: Int64?
    /// Messages that will never be readable (keys withheld or lost).
    package let unreadable: Int64
    /// Messages waiting for their keys.
    package let waitingForKeys: Int64

    /// Facts from their parts.
    package init(
        room: RoomId, name: UserText, encrypted: Bool, history: SearchHistoryReach, searchedBackTo: Int64?, unreadable: Int64, waitingForKeys: Int64
    ) {
        self.room = room
        self.name = name
        self.encrypted = encrypted
        self.history = history
        self.searchedBackTo = searchedBackTo
        self.unreadable = unreadable
        self.waitingForKeys = waitingForKeys
    }
}

/// How much of a conversation's history this Mac holds (spec C4).
package enum SearchHistoryReach: String, Sendable, Hashable, CaseIterable {
    /// All of it.
    case complete
    /// Back to a date, with older history missing.
    case partial
    /// Nothing older than what sign-in brought.
    case notDownloaded = "not_downloaded"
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

/// Why the reader cannot answer.
package enum MessageSearchFailure: Error, Sendable, Hashable {
    /// The index cannot answer at all (`search_unavailable`).
    case unavailable
    /// The snapshot's index is gone, a rebuild ran (`cursor_expired`).
    case snapshotGone
}
