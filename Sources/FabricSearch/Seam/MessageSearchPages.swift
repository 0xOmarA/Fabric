package import FabricCore
package import FabricStore

/// What one page request through the seam carries (`docs/research/search-spec-proposal.md#the-search-engine-contract`, step A2): the text as the
/// person typed it, which today's engine reads, and the same text parsed by the query language (or a program's
/// structured input), which the search file's engine reads; the sort; the scope the query keeps; the conversations
/// the asker may see (a program's grant), which every engine applies inside its query; and where the page starts.
///
/// ```swift
/// let request = MessagePageRequest(typed: UserText("pricing from:@sara"), query: parsed, sort: .relevance, scope: .account,
///     visible: .everything, after: nil, sequence: 4)
/// ```
package struct MessagePageRequest: Sendable, Equatable {
    /// The text as typed, modifier clauses included (Q9).
    package let typed: UserText
    /// The query, parsed by `SearchQueryParser` or built by a program's structured input.
    package let query: StructuredQuery
    /// The order asked for (R1).
    package let sort: SearchSort
    /// The conversations the query keeps.
    package let scope: SearchScope
    /// The conversations the asker may see.
    package let visible: SearchVisibility
    /// Where the page starts: nil for the first page.
    package let after: MessagePageCursor?
    /// The most hits the page holds: 30 in the window (P2), up to 50 for a program, within `pageSizes`.
    package let pageSize: Int

    /// The page sizes an engine answers; a request outside is brought within.
    package static let pageSizes = 1...50
    /// The view's sequence: a newer one supersedes this request (P4).
    package let sequence: UInt64
    /// The window skips an empty writer drain and only needs a total count.
    package let interactive: Bool

    /// A request from its parts.
    package init(
        typed: UserText, query: StructuredQuery, sort: SearchSort, scope: SearchScope, visible: SearchVisibility, after: MessagePageCursor?,
        pageSize: Int = 30, sequence: UInt64, interactive: Bool = false
    ) {
        self.typed = typed
        self.query = query
        self.sort = sort
        self.scope = scope
        self.visible = visible
        self.after = after
        self.pageSize = min(max(pageSize, Self.pageSizes.lowerBound), Self.pageSizes.upperBound)
        self.sequence = sequence
        self.interactive = interactive
    }
}

/// The conversations an asker may see: the window sees every one; a program sees what its grant shows (AA 4.10). An
/// engine applies this inside its query, so no page, count or total is ever computed over a hidden conversation.
package enum SearchVisibility: Sendable, Hashable {
    /// Every conversation of the account.
    case everything
    /// Only these.
    case only(Set<RoomId>)
}

/// Where the next page starts, opaque to every caller (a program receives it as text). It names the engine and the
/// first page's snapshot, so every page of one query comes from the engine that answered its first page and from the
/// same moment: one list never mixes the two engines, and a list that is open when its scope moves to the search file
/// does not change under the person.
package struct MessagePageCursor: Sendable, Hashable {
    /// The engine that answered the first page.
    package let engine: SearchEngineChoice
    /// The first page's moment.
    package let snapshot: MessagePageMoment
    /// The engine's own continuation, encoded by it.
    package let token: [UInt8]

    /// A cursor from its parts.
    package init(engine: SearchEngineChoice, snapshot: MessagePageMoment, token: [UInt8]) {
        self.engine = engine
        self.snapshot = snapshot
        self.token = token
    }
}

/// The moment of a first page: later pages see the index as it was then (no repeats, no gaps), and a snapshot of a
/// file that is gone (a rebuild, a damaged file replaced) expires the cursor.
package struct MessagePageMoment: Sendable, Hashable {
    /// The search file's salt, which every new file draws afresh (not its page key's generation, which a file discarded
    /// after damage keeps); empty for today's index.
    package let file: [UInt8]
    /// The newest document the first page could see, as the index orders documents.
    package let mark: Int64

    /// A snapshot from its parts.
    package init(file: [UInt8], mark: Int64) {
        self.file = file
        self.mark = mark
    }
}

/// One page.
package struct MessagePageAnswer: Sendable, Equatable {
    /// The engine that answered; never shown to the person (nothing in the window names an engine).
    package let answeredBy: SearchEngineChoice
    /// The order the hits are in: the sort asked for when the engine honours it, else the one it used (today's engine
    /// lists newest first whatever was asked), so a summary never claims an order the page does not have.
    package let sort: SearchSort
    /// The hits, in the request's sort.
    package let hits: [MessagePageHit]
    /// The next page's start, nil at the end.
    package let next: MessagePageCursor?
    /// The first page's moment, the same on every page of one query.
    package let snapshot: MessagePageMoment
    /// Which matches Most Relevant ranked (O9); `.everyMatch` under Newest and Oldest.
    package let ranked: RankingBound
    /// What this engine searched in the request's scope, as it searched it: the coverage note is built from this alone,
    /// so it is true of the engine that answered.
    package let coverage: SearchCoverageReport
    /// Hits the account store did not vouch for and left out (they go to the damage sink).
    package let withheld: Int
    /// The page's counted work.
    package let work: MessagePageWork

    /// An answer from its parts.
    package init(
        answeredBy: SearchEngineChoice, sort: SearchSort, hits: [MessagePageHit], next: MessagePageCursor?, snapshot: MessagePageMoment,
        ranked: RankingBound, coverage: SearchCoverageReport, withheld: Int, work: MessagePageWork
    ) {
        self.answeredBy = answeredBy
        self.sort = sort
        self.hits = hits
        self.next = next
        self.snapshot = snapshot
        self.ranked = ranked
        self.coverage = coverage
        self.withheld = withheld
        self.work = work
    }
}

/// One hit: what a card, a program's result and a jump need, from either engine.
package struct MessagePageHit: Sendable, Equatable {
    /// The event.
    package let event: EventId
    /// Its conversation.
    package let room: RoomId
    /// Its sender; nil for a server hit whose sender the store does not hold.
    package let sender: UserId?
    /// Its thread's root, for a reply.
    package let threadRoot: EventId?
    /// What it is (filters, the card's badges).
    package let kinds: SearchMessageKinds
    /// The text as searched.
    package let text: UserText
    /// Its document key: message-time order, and the time a card shows.
    package let key: SearchDocKey
    /// R10's score under Most Relevant; nil under Newest and Oldest, and from today's engine.
    package let score: Double?
    /// What to mark in `text`.
    package let marks: MessageHitMarks
    /// What the account store said of it.
    package let standing: MessageHitStanding

    /// Whether a body match outside the retained mention history supplied this hit.
    package let olderMention: Bool

    /// A hit from its parts.
    package init(
        event: EventId, room: RoomId, sender: UserId?, threadRoot: EventId?, kinds: SearchMessageKinds, text: UserText, key: SearchDocKey, score: Double?,
        marks: MessageHitMarks, standing: MessageHitStanding, olderMention: Bool = false
    ) {
        self.event = event
        self.room = room
        self.sender = sender
        self.threadRoot = threadRoot
        self.kinds = kinds
        self.text = text
        self.key = key
        self.score = score
        self.marks = marks
        self.standing = standing
        self.olderMention = olderMention
    }
}

/// What a card marks in a hit's text.
package enum MessageHitMarks: Sendable, Equatable {
    /// Exactly these spans, graded (S17): the search file's engine.
    case spans([MatchSpan])
    /// The query's terms, found again in the text: today's engine.
    case queryTerms
    /// The server's highlights (DC 14.9).
    case serverHighlights([UserText])
}

/// What the account store said of a hit (the search file's reader asks it of every hit): two facts, since old messages
/// of a conversation the person left are the usual evicted hits, and the card says both.
package struct MessageHitStanding: Sendable, Hashable {
    /// Whether the person is still in the conversation.
    package enum Conversation: Sendable, Hashable {
        /// Joined.
        case joined
        /// Left, removed or banned. The card shows that the person has left.
        case left
        /// Never joined, a public conversation anyone may read; the card says so.
        case notJoined
    }

    /// Whether the store still holds the event.
    package enum Event: Sendable, Hashable {
        /// Held: the card reads the store.
        case held
        /// Evicted: the card is drawn from the search record (DC 3.6 `search_kept`) and opening it fetches its context.
        case evicted
    }

    /// The conversation.
    package let conversation: Conversation
    /// The event.
    package let event: Event

    /// A standing from its two facts.
    package init(conversation: Conversation, event: Event) {
        self.conversation = conversation
        self.event = event
    }

    /// In a joined conversation, the event held: every hit of today's engine.
    package static let current = MessageHitStanding(conversation: .joined, event: .held)
}

/// What one engine searched in a scope, per conversation, from the store's own facts; names are the window's and the
/// tool's to add.
package struct SearchCoverageReport: Sendable, Equatable {
    /// The conversations in scope the asker may see.
    package let searched: Int
    /// Those not searched completely, with why.
    package let incomplete: [SearchConversationCoverage]
    /// While the search file's engine answers over a file still being built (after `search` 4, or a damaged file
    /// rebuilt): documents searchable so far and documents to search ("Still preparing search: 62% …").
    package let preparing: SearchPreparing?

    /// A report from its parts.
    package init(searched: Int, incomplete: [SearchConversationCoverage], preparing: SearchPreparing?) {
        self.searched = searched
        self.incomplete = incomplete
        self.preparing = preparing
    }
}

/// One conversation whose search was not complete, as the store and the answering engine know it.
package struct SearchConversationCoverage: Sendable, Equatable {
    /// The conversation.
    package let room: RoomId
    /// How far its stored history reaches (backbone 5.5).
    package let history: HistoryReach
    /// The oldest moment from which everything newer is held (C6), when the engine read it.
    package let searchedBack: SearchedHistory?
    /// Stored messages waiting for their keys.
    package let waitingForKeys: Int
    /// Stored messages the answering engine has not indexed yet.
    package let queued: Int
    /// Stored messages that will never be searchable (keys withheld or lost, malformed).
    package let unreadable: Int
    /// Messages the analyser cut (C11); 0 from today's engine.
    package let cut: Int

    /// Facts from their parts.
    package init(
        room: RoomId, history: HistoryReach, searchedBack: SearchedHistory?, waitingForKeys: Int, queued: Int, unreadable: Int, cut: Int
    ) {
        self.room = room
        self.history = history
        self.searchedBack = searchedBack
        self.waitingForKeys = waitingForKeys
        self.queued = queued
        self.unreadable = unreadable
        self.cut = cut
    }
}

/// How much of the search file is built, both sides counted.
package struct SearchPreparing: Sendable, Hashable {
    /// Documents in the file.
    package let searchable: Int
    /// Documents the store holds to put there.
    package let total: Int

    /// Progress from its parts.
    package init(searchable: Int, total: Int) {
        self.searchable = searchable
        self.total = total
    }
}

/// Counted work of one page through the seam (DC 17): what each engine counts.
package struct MessagePageWork: Sendable, Hashable {
    /// Virtual-machine steps of the page's statements, on every snapshot it read.
    package let statementSteps: Int64
    /// Pager page requests on the search file; 0 for today's engine.
    package let pageRequests: Int64
    /// Matches scored (search file) or candidates verified (today's engine).
    package let matchesExamined: Int

    /// Work from its parts.
    package init(statementSteps: Int64, pageRequests: Int64, matchesExamined: Int) {
        self.statementSteps = statementSteps
        self.pageRequests = pageRequests
        self.matchesExamined = matchesExamined
    }
}

/// How a page ended.
package enum MessagePageOutcome: Sendable {
    /// The page.
    case page(MessagePageAnswer)
    /// A newer query of the view started first.
    case superseded
}

/// Counts of a query (S16, P3): per conversation and per sender over every match, and the total up to a cap.
package struct MessagePageCounts: Sendable, Equatable {
    /// Matches per conversation.
    package let conversations: [RoomId: Int]
    /// Matches per sender.
    package let senders: [UserId: Int]
    /// Every match, up to the cap.
    package let total: Int
    /// False when counting stopped at the cap ("1,000+").
    package let exact: Bool

    /// Counts from their parts.
    package init(conversations: [RoomId: Int], senders: [UserId: Int], total: Int, exact: Bool) {
        self.conversations = conversations
        self.senders = senders
        self.total = total
        self.exact = exact
    }
}

/// What an engine honours (`docs/research/search-spec-proposal.md#the-search-engine-contract`), so the window and the tool offer nothing else.
package struct SearchAbilities: OptionSet, Sendable, Hashable {
    /// The bits.
    package let rawValue: Int

    /// Abilities of `rawValue`.
    package init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Most Relevant (R1).
    package static let relevance = SearchAbilities(rawValue: 1 << 0)
    /// Oldest first (R1). Newest first every engine honours.
    package static let oldest = SearchAbilities(rawValue: 1 << 1)
    /// `from:`.
    package static let from = SearchAbilities(rawValue: 1 << 2)
    /// `in:`.
    package static let inConversation = SearchAbilities(rawValue: 1 << 3)
    /// `with:`.
    package static let with = SearchAbilities(rawValue: 1 << 4)
    /// `has:link`.
    package static let hasLink = SearchAbilities(rawValue: 1 << 5)
    /// `has:file`.
    package static let hasFile = SearchAbilities(rawValue: 1 << 6)
    /// `has:image`.
    package static let hasImage = SearchAbilities(rawValue: 1 << 7)
    /// `has:pin`.
    package static let hasPin = SearchAbilities(rawValue: 1 << 8)
    /// `has:reaction`.
    package static let hasReaction = SearchAbilities(rawValue: 1 << 9)
    /// `is:thread`.
    package static let isThread = SearchAbilities(rawValue: 1 << 10)
    /// `is:dm`.
    package static let isDirect = SearchAbilities(rawValue: 1 << 11)
    /// `before:`, `after:`, `on:`, `during:`.
    package static let dates = SearchAbilities(rawValue: 1 << 12)
    /// `-word`.
    package static let exclusions = SearchAbilities(rawValue: 1 << 13)
    /// `"a phrase"`.
    package static let phrases = SearchAbilities(rawValue: 1 << 14)
    /// `term*`.
    package static let prefixes = SearchAbilities(rawValue: 1 << 15)
    /// `OR`.
    package static let or = SearchAbilities(rawValue: 1 << 16)
    /// Counts per kind, conversation and person (S16).
    package static let counts = SearchAbilities(rawValue: 1 << 17)
    /// Corrections of typing mistakes (T).
    package static let corrections = SearchAbilities(rawValue: 1 << 18)
    /// `mentions:`, with `mentions:me` answered from retained message and highlight evidence.
    package static let mentions = SearchAbilities(rawValue: 1 << 19)

    /// Every filter of the query language the reader runs.
    package static let filters: SearchAbilities = [
        .from, .inConversation, .with, .hasLink, .hasFile, .hasImage, .hasPin, .hasReaction, .isThread, .isDirect, .dates,
    ]
    /// What the search file's reader honours.
    package static let searchFile: SearchAbilities = [.relevance, .oldest, .filters, .exclusions, .phrases, .prefixes, .or, .mentions, .counts, .corrections]
    /// What today's engine honours: quoted phrases, newest first.
    package static let todaysIndex: SearchAbilities = [.phrases]
}

extension SearchAbilities {
    /// Whether an engine with these abilities answers `request` as asked: its order, and every condition of its query
    /// (a conversation's `in:` is the request's scope, which every engine keeps).
    package func honours(_ request: MessagePageRequest) -> Bool {
        var needed: SearchAbilities = []
        switch request.sort {
        case .relevance: needed.insert(.relevance)
        case .oldest: needed.insert(.oldest)
        case .newest: break
        }
        for requirement in request.query.requirements {
            if requirement.anyOf.count > 1 {
                needed.insert(.or)
            }
            for condition in requirement.anyOf {
                if condition.excluded {
                    needed.insert(.exclusions)
                }
                needed.formUnion(Self.needed(by: condition.test))
            }
        }
        return isSuperset(of: needed)
    }

    /// What answering `test` takes.
    private static func needed(by test: QueryTest) -> SearchAbilities {
        switch test {
        case .term(_, let beginning): beginning ? .prefixes : []
        case .phrase: .phrases
        case .sender: .from
        case .with: .with
        case .mentions: .mentions
        case .conversation: []
        case .time: .dates
        case .has(.link): .hasLink
        case .has(.image): .hasImage
        case .has(.pin): .hasPin
        case .has(.reaction), .reaction: .hasReaction
        case .has(.file), .has(.video), .has(.audio), .has(.poll), .has(.location), .fileType: .hasFile
        case .inThread: .isThread
        case .inDirectConversation: .isDirect
        }
    }
}

extension MessagePageCursor {
    /// A cursor read back from its parts, the engine as `engineName` wrote it; nil for a name no engine has. A page
    /// keeps a cursor as text without naming the engine that wrote it (the switch's third condition).
    package init?(engineName: String, snapshot: MessagePageMoment, token: [UInt8]) {
        guard let engine = SearchEngineChoice(rawValue: engineName) else {
            return nil
        }
        self.init(engine: engine, snapshot: snapshot, token: token)
    }

    /// The name of the engine that wrote the cursor, as `init?(engineName:snapshot:token:)` reads it back.
    package var engineName: String {
        engine.rawValue
    }
}
