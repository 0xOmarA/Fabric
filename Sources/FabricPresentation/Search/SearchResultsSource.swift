package import FabricSearch
package import FabricCore
package import Foundation

/// Where the results page's data comes from (DESIGN.md 3.6.3 to 3.6.6; spec S11 to S19, R1, R2, T4, T5): a
/// presentation-side mirror of the engine's reader (`SearchIndexReading`, `docs/research/search-engine-options.md`
/// section 4.7 item 5), with `SearchStandInSource` behind it until the engine exists.
///
/// The three calls are the reader's three: `page` is `page(_:use:)`, `counts` is `counts(_:)`, `corrections(of:)` is
/// `corrections(of:)`. Where they differ:
/// - The request carries the field's text (Q9); the engine's carries part F's `StructuredQuery`. Until F's types land
///   the text is read by `SearchFilterText`, the page's one seam onto the query language.
/// - A page lists one kind (S12): messages are the engine's ranked hits; files (O5), conversations and people
///   (M25, DC 14.6) come from their own queries behind the same call.
/// - A message hit carries the engine's record, score and graded match spans, and the facts a card draws beyond them
///   (names, the context line, files, replies), which the adapter reads once per page as today's describer does.
/// - `counts` answers per kind, which the count line and the kind chooser show; the engine counts per filter value (a
///   conversation, a person), whose sum is the message count.
/// - The coverage note's facts are the page's own input (`SearchPageModel.coverage`), joined with the page's ranking
///   bound, unless a first page carries the facts of the engine that answered it (`SearchResultsPage.coverage`).
/// - `values(of:typed:for:)` fills the From and In popovers from the rooms and people lists, not the engine.
///
/// ```swift
/// let request = SearchPageRequest(text: "pricing from:@sara:example.org", kind: .messages, sort: .relevance)
/// let page = try await source.page(request)
/// let counts = try await source.counts(request)
/// ```
nonisolated package protocol SearchResultsSource: Sendable {
    /// One page of `request`'s kind, in its sort.
    func page(_ request: SearchPageRequest) async throws(SearchPageFailure) -> SearchResultsPage
    /// How many results each kind holds for `request`'s text (S16); a kind not listed is not counted yet.
    func counts(_ request: SearchPageRequest) async throws(SearchPageFailure) -> [SearchResultKind: SearchCount]
    /// The corrections of a term typed (T1, T2), best first; none when it is spelt as the index has it.
    func corrections(of term: String) async -> [String]
    /// The values a filter popover offers for `typed`, or a failure when its directory cannot be read.
    func values(of facet: SearchFilterFacet, typed: String, for request: SearchPageRequest) async throws(SearchPageFailure) -> [SearchFacetValue]
    /// The orders the engine answering can honour, in the sort menu's order (the seam's `abilities`): the page never
    /// offers another (the owner's report of 2026-11-18).
    func sorts() async -> [SearchPageSort]
    /// The quick toggles and filter popovers the engine answering can honour (the seam's `abilities`): the page offers
    /// no other, since a filter the engine cannot answer is never shown (the lead's rule of 2026-11-18 20:45).
    func filters() async -> SearchHonouredFilters
    /// Continues an explicitly requested search of older messages from a query offered by this source.
    func olderMessages(_ query: SearchQuery, using pager: ServerSearchPager?) async -> SearchOlderPage
}

extension SearchResultsSource {
    /// Every order, for a source that honours them all.
    package func sorts() async -> [SearchPageSort] {
        SearchPageSort.allCases
    }

    /// Every toggle and popover, for a source that honours them all.
    package func filters() async -> SearchHonouredFilters {
        .every
    }

    /// A source without server history never offers a request.
    package func olderMessages(_ query: SearchQuery, using pager: ServerSearchPager?) async -> SearchOlderPage {
        .finished
    }
}

/// What an explicit request to search older messages produced.
nonisolated package enum SearchOlderPage: Sendable {
    /// Results of this page and the same pager for the following page, if any.
    case results([SearchResultItem], more: ServerSearchPager?)
    /// No eligible room remains or the search has already finished.
    case finished
    /// The server refused the page, keeping its position for Retry.
    case failed(ServerSearchFailure, retry: ServerSearchPager?)
}

/// The quick toggles and filter popovers a source's engine can honour.
nonisolated package struct SearchHonouredFilters: Sendable, Hashable {
    /// The toggles of the filter row it answers.
    package let toggles: Set<SearchQuickToggle>
    /// The popovers whose values it answers: people for `from:`, conversations for `in:`.
    package let facets: Set<SearchFilterFacet>

    /// Every toggle and popover.
    package static let every = SearchHonouredFilters(toggles: Set(SearchQuickToggle.allCases), facets: [.people, .conversations])

    /// These toggles and popovers.
    package init(toggles: Set<SearchQuickToggle>, facets: Set<SearchFilterFacet>) {
        self.toggles = toggles
        self.facets = facets
    }
}

/// A request for one page (S12, S15): the engine's `SearchRequest`.
nonisolated package struct SearchPageRequest: Sendable, Hashable {
    /// The query as the field holds it, modifier clauses included (Q9).
    package let text: String
    /// The kind listed.
    package let kind: SearchResultKind
    /// The order.
    package let sort: SearchPageSort
    /// Where the page starts: `nil` for the first page.
    package let cursor: SearchPageCursor?
    /// The most items the page holds: 30, P2's first page.
    package let pageSize: Int

    /// A request of these parts.
    package init(text: String, kind: SearchResultKind, sort: SearchPageSort, cursor: SearchPageCursor? = nil, pageSize: Int = 30) {
        self.text = text
        self.kind = kind
        self.sort = sort
        self.cursor = cursor
        self.pageSize = pageSize
    }

    /// The same request for another kind, from its first page.
    package func listing(_ other: SearchResultKind) -> SearchPageRequest {
        SearchPageRequest(text: text, kind: other, sort: sort, pageSize: pageSize)
    }

    /// The same request with other words, from its first page (a correction).
    package func searching(_ other: String) -> SearchPageRequest {
        SearchPageRequest(text: other, kind: kind, sort: sort, pageSize: pageSize)
    }
}

/// The kinds the kind chooser offers (S12): there is no "All".
nonisolated package enum SearchResultKind: Sendable, Hashable, CaseIterable {
    /// Message cards.
    case messages
    /// Files whose name or caption matches (O5).
    case files
    /// Conversations and spaces the account is in or invited to.
    case conversations
    /// People.
    case people
}

/// The orders of the sort line (R1): part F's `SearchSort`.
nonisolated package enum SearchPageSort: Sendable, Hashable, CaseIterable {
    /// Most Relevant, the default (R3 to R10).
    case relevance
    /// Newest first.
    case newest
    /// Oldest first.
    case oldest
}

/// Where the next page starts, opaque to the page: the engine's `SearchCursor`, sealed with the query, kind and sort.
nonisolated package struct SearchPageCursor: Sendable, Hashable {
    /// The source's own token.
    package let token: String

    /// A cursor of `token`.
    package init(_ token: String) {
        self.token = token
    }
}

/// Why a page could not be listed.
nonisolated package enum SearchPageFailure: Error, Sendable, Equatable {
    /// The index could not be read: 3.6.6's error state, with Try Again.
    case unavailable
    /// The cursor belongs to another query or its snapshot is gone: the page starts again from the first page.
    case cursorExpired
}

/// One page: the engine's `RankedPage`.
nonisolated package struct SearchResultsPage: Sendable, Equatable {
    /// The items of the request's kind, in its sort.
    package let items: [SearchResultItem]
    /// Whether every match was ranked (O9): the coverage note says so when it was not.
    package let ranked: SearchRankingBound
    /// Filters whose value names nothing (S7, Q6): when any is listed the page holds no items.
    package let unresolved: [SearchUnresolvedFilter]
    /// The next page, if any.
    package let next: SearchPageCursor?
    /// What the engine that answered this first page searched, for the coverage note; nil from a source that leaves the
    /// note to the page's own input, and on every later page.
    package let coverage: SearchCoverageFacts?

    /// Whether a result was matched by name outside the retained mention history.
    package let olderMention: Bool
    /// A first message page may offer to extend the search to older unencrypted history.
    package let olderQuery: SearchQuery?

    /// A page of these parts.
    package init(
        items: [SearchResultItem], ranked: SearchRankingBound = .everyMatch, unresolved: [SearchUnresolvedFilter] = [], next: SearchPageCursor? = nil,
        coverage: SearchCoverageFacts? = nil, olderMention: Bool = false, olderQuery: SearchQuery? = nil
    ) {
        self.items = items
        self.ranked = ranked
        self.unresolved = unresolved
        self.next = next
        self.coverage = coverage
        self.olderMention = olderMention
        self.olderQuery = olderQuery
    }
}

/// Whether ranking covered every match (O9): the engine's `RankingBound`.
nonisolated package enum SearchRankingBound: Sendable, Hashable {
    /// Every match was ranked.
    case everyMatch
    /// Only the newest this many were: "Ranked among the newest 5,000 matches.".
    case newest(Int)
}

/// A kind's count (S16).
nonisolated package enum SearchCount: Sendable, Hashable {
    /// Exactly this many.
    case exact(Int)
    /// Counting stopped at this bound: "1,000+".
    case atLeast(Int)
}

/// One result.
nonisolated package enum SearchResultItem: Sendable, Equatable {
    /// A message (C64's card): the engine's `RankedHit`, described.
    case message(SearchMessageResult)
    /// A file.
    case file(SearchFileHit)
    /// A conversation or space.
    case conversation(SearchConversationHit)
    /// A person.
    case person(SearchPersonHit)
}

/// How a matched span matched (R4): the engine's `MatchGrade`.
nonisolated package enum SearchMatchGrade: Int, Sendable, Hashable, Comparable {
    /// A corrected word (T).
    case corrected = 3
    /// A word's beginning (`prefix*`).
    case beginning = 5
    /// Another form of the word (M12).
    case form = 7
    /// A part of an identifier (M2, O7).
    case part = 8
    /// The word, folded (M18, M19).
    case folded = 9
    /// The word with the same accents.
    case accented = 10

    /// Grades order by how good the match is.
    package static func < (lhs: SearchMatchGrade, rhs: SearchMatchGrade) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// A matched span of a text in UTF-16 offsets, as `NSString` counts, and its grade: the engine's `MatchSpan`.
nonisolated package struct SearchMatchSpan: Sendable, Hashable {
    /// The units.
    package let range: Range<Int>
    /// How it matched.
    package let grade: SearchMatchGrade

    /// A span over `range` of `grade`.
    package init(_ range: Range<Int>, grade: SearchMatchGrade) {
        self.range = range
        self.grade = grade
    }
}

/// The stored facts of a message hit: the engine's `SearchRecord`, with the time its document key holds.
nonisolated package struct SearchPageRecord: Sendable, Hashable {
    /// The event.
    package let event: EventId
    /// Its conversation.
    package let room: RoomId
    /// Its sender.
    package let sender: UserId
    /// Its thread's root, for a reply.
    package let threadRoot: EventId?
    /// What it is: the seam's kinds (`FabricSearch`), the same set the engine stores.
    package let kinds: SearchMessageKinds
    /// Its text, as the transcript shows it.
    package let text: String
    /// When it was sent (the document key's time, DC 14.3).
    package let sent: Date

    /// A record of these parts.
    package init(event: EventId, room: RoomId, sender: UserId, threadRoot: EventId?, kinds: SearchMessageKinds, text: String, sent: Date) {
        self.event = event
        self.room = room
        self.sender = sender
        self.threadRoot = threadRoot
        self.kinds = kinds
        self.text = text
        self.sent = sent
    }

    /// The timeline the event is in: a reply opens in its thread.
    package var thread: ThreadSelection {
        threadRoot.map { .thread(root: $0) } ?? .main
    }
}

/// A message hit (S17): the engine's `RankedHit` and what its card draws beyond the record.
nonisolated package struct SearchMessageResult: Sendable, Equatable {
    /// The stored facts.
    package let record: SearchPageRecord
    /// Its score under Most Relevant.
    package let score: Double
    /// The words that matched, in the form the message has them (S17).
    package let matches: [SearchMatchSpan]
    /// The sender's name as the room shows it.
    package let senderName: String
    /// The context line.
    package let context: SearchCardContext
    /// Whether it was edited.
    package let edited: Bool
    /// Its files, in order.
    package let files: [SearchAttachment]
    /// Its thread's replies, for a root with replies.
    package let replies: SearchReplies?
    /// Where it was found.
    package let found: SearchFoundWhere
    /// What the account's store said of it: a left conversation's hit stays findable and says so; an evicted event's
    /// card is drawn from the record alone (the engine's `ShownHit`).
    package let standing: SearchHitStanding
    /// What the store knows of the message's encryption and sender verification, if the event is available.
    package let authenticity: AuthenticityMark?
    /// The body's style before the full message row is prepared.
    package let bodyStyle: MessageStyle

    /// A message hit of these parts.
    package init(
        record: SearchPageRecord, score: Double, matches: [SearchMatchSpan], senderName: String, context: SearchCardContext, edited: Bool = false,
        files: [SearchAttachment] = [], replies: SearchReplies? = nil, found: SearchFoundWhere = .thisMac, standing: SearchHitStanding = .current,
        authenticity: AuthenticityMark? = nil, bodyStyle: MessageStyle = .text
    ) {
        self.record = record
        self.score = score
        self.matches = matches
        self.senderName = senderName
        self.context = context
        self.edited = edited
        self.files = files
        self.replies = replies
        self.found = found
        self.standing = standing
        self.authenticity = authenticity
        self.bodyStyle = bodyStyle
    }

    /// The sender as a card names them.
    package var sender: SearchSender {
        SearchSender(user: record.sender, name: senderName)
    }
}

/// What the account's store said of a listed hit (the engine's `ShownHit`). Hits the store would not vouch for never
/// reach the page: the engine's `RankedPage.refused` goes to its damage sink, so the page mirrors no such list.
nonisolated package struct SearchHitStanding: Sendable, Hashable {
    /// The person's relation to the hit's conversation.
    package let conversation: SearchHitConversation
    /// Whether the store still holds the event.
    package let event: SearchHitEvent

    /// Joined, the event held.
    package static let current = SearchHitStanding(conversation: .joined, event: .held)

    /// A standing of these parts.
    package init(conversation: SearchHitConversation, event: SearchHitEvent) {
        self.conversation = conversation
        self.event = event
    }
}

/// The person's relation to a hit's conversation.
nonisolated package enum SearchHitConversation: Sendable, Hashable {
    /// Joined.
    case joined
    /// Left or removed: still findable, and the card says "Left".
    case left
}

/// Whether the store still holds a hit's event.
nonisolated package enum SearchHitEvent: Sendable, Hashable {
    /// As the record says.
    case held
    /// Evicted: the record is the only copy of its text, and the card is drawn from it.
    case evicted
}

/// Where a result was found (SEARCH-08).
nonisolated package enum SearchFoundWhere: Sendable, Hashable {
    /// On this Mac, or both on this Mac and on the server.
    case thisMac
    /// Only the server found it: the "On Server" chip.
    case serverOnly
}

/// A file of a message, drawn under its text.
nonisolated package struct SearchAttachment: Sendable, Hashable {
    /// Its name.
    package let name: String
    /// What it is.
    package let kind: SearchFileKind

    /// A file `name` of `kind`.
    package init(name: String, kind: SearchFileKind) {
        self.name = name
        self.kind = kind
    }
}

/// How a result presents a message's attached file.
nonisolated package enum SearchFileKind: Sendable, Hashable {
    /// A photo or video shown with a thumbnail.
    case visual
    /// A document shown with its name and file mark.
    case document
}

/// A thread's replies under its root's card.
nonisolated package struct SearchReplies: Sendable, Hashable {
    /// How many replies.
    package let count: Int
    /// When the last one was sent.
    package let last: Date
    /// The last repliers, newest first, at most four drawn.
    package let repliers: [SearchSender]

    /// Replies of these parts.
    package init(count: Int, last: Date, repliers: [SearchSender]) {
        self.count = count
        self.last = last
        self.repliers = repliers
    }
}

/// A file hit (O5: its name or caption matched).
nonisolated package struct SearchFileHit: Sendable, Equatable {
    /// The event carrying it.
    package let event: EventId
    /// Its room.
    package let room: RoomId
    /// The file.
    package let file: SearchAttachment
    /// The sender.
    package let sender: SearchSender
    /// The room's name as the context line writes it.
    package let roomName: String
    /// When it was sent.
    package let sent: Date
    /// The matched spans of the name.
    package let matches: [SearchMatchSpan]

    /// A file hit of these parts.
    package init(event: EventId, room: RoomId, file: SearchAttachment, sender: SearchSender, roomName: String, sent: Date, matches: [SearchMatchSpan]) {
        self.event = event
        self.room = room
        self.file = file
        self.sender = sender
        self.roomName = roomName
        self.sent = sent
        self.matches = matches
    }
}

/// A conversation hit.
nonisolated package struct SearchConversationHit: Sendable, Equatable {
    /// The conversation as search lists it.
    package let conversation: SearchConversation
    /// The matched spans of its name.
    package let matches: [SearchMatchSpan]

    /// A conversation hit.
    package init(conversation: SearchConversation, matches: [SearchMatchSpan]) {
        self.conversation = conversation
        self.matches = matches
    }
}

/// A person hit.
nonisolated package struct SearchPersonHit: Sendable, Equatable {
    /// The person.
    package let user: UserId
    /// Their display name.
    package let name: String
    /// Whether a direct conversation with them exists.
    package let direct: Bool
    /// The matched spans of the name.
    package let matches: [SearchMatchSpan]

    /// A person hit.
    package init(user: UserId, name: String, direct: Bool, matches: [SearchMatchSpan]) {
        self.user = user
        self.name = name
        self.direct = direct
        self.matches = matches
    }
}

/// A filter whose value names nothing (S7).
nonisolated package struct SearchUnresolvedFilter: Sendable, Hashable {
    /// The modifier.
    package let modifier: SearchModifier
    /// The value as typed.
    package let value: String
    /// The closest matches.
    package let candidates: [SearchFacetValue]

    /// An unresolved filter.
    package init(modifier: SearchModifier, value: String, candidates: [SearchFacetValue]) {
        self.modifier = modifier
        self.value = value
        self.candidates = candidates
    }
}

/// The popovers of the filter row.
nonisolated package enum SearchFilterFacet: Sendable, Hashable {
    /// People, for `from:`, `with:` and `mentions:`.
    case people
    /// Conversations and spaces, for `in:`.
    case conversations
}

/// A value a popover offers: the clause value it writes, the name it shows, its picture and whether it is recent.
nonisolated package struct SearchFacetValue: Sendable, Hashable {
    /// What the clause writes: a user ID, `#alias:server`, or a name.
    package let value: String
    /// The name shown.
    package let name: String
    /// The picture beside it.
    package let mark: SearchFacetMark
    /// Whether it is in the "Recent" section.
    package let recent: Bool
    /// The canonical address to show when several matches share one display name.
    package let address: String?

    /// A value of these parts, optionally with a readable address separate from the clause.
    package init(value: String, name: String, mark: SearchFacetMark, recent: Bool, address: String? = nil) {
        self.value = value
        self.name = name
        self.mark = mark
        self.recent = recent
        self.address = address
    }
}

/// The picture of a popover row.
nonisolated package enum SearchFacetMark: Sendable, Hashable {
    /// A person's avatar.
    case person(UserId)
    /// A conversation's mark.
    case room(SearchRoomMark)
}
