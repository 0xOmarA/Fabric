package import FabricCore
package import FabricSearch
package import Foundation
internal import Synchronization

// Where the new suggestions panel's data comes from, each behind one small protocol so the parts being built elsewhere
// replace a stand-in in one place: the query language (part F, `Sources/FabricSearch/Language`) reads the text at the
// caret; the directories list conversations and people, ordered by R12 with use signals the store does not keep yet;
// recent searches (O6, V4) wait for their store step; message previews wait for the new engine.

// MARK: The text at the caret (part F)

/// Reads the field's text at the caret: which clause the caret is in and what it is (Q15, Q16, Q13, M15), and the plain
/// terms. Part F's parser replaces `SearchTextReaderStandIn` behind this.
nonisolated package protocol SearchTextReader: Sendable {
    /// `text` read with the caret at `caret` (UTF-16).
    func read(_ text: String, caret: Int) -> SearchTextReading
}

/// The stand-in reading until part F's offers land: clauses split at spaces outside quotes; `name:` with a known modifier
/// name is a modifier clause (Q4: any other is text); `-` excludes; uppercase `OR` is an operator.
nonisolated package struct SearchTextReaderStandIn: SearchTextReader {
    /// A reader.
    package init() {}

    /// `text` read at `caret`.
    package func read(_ text: String, caret: Int) -> SearchTextReading {
        let clauses = Self.clauses(of: text)
        var terms: [String] = []
        var hasIn = false
        for clause in clauses {
            switch clause.kind {
            case .term(let term, let excluded, _) where !excluded: terms.append(term)
            case .modifier(.in, _, _): hasIn = true
            case .term, .modifier, .missing, .or: break
            }
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return SearchTextReading(text: text, caret: caret, place: .nothing, terms: [], lastTerm: nil, hasConversationFilter: false)
        }
        let atCaret = clauses.last { $0.range.lowerBound < caret && caret <= $0.range.upperBound }
        var place = SearchCaretPlace.words
        var lastTerm: (text: String, range: Range<Int>)?
        if let atCaret {
            switch atCaret.kind {
            case .missing(let missing):
                place = .missing(missing)
            case .modifier(let modifier, let value, _):
                place = .modifierValue(modifier, value: value, range: atCaret.range)
            case .term(let term, let excluded, let quoted):
                let letters = term.filter { $0.isLetter || $0.isNumber }.count
                if !quoted, term.hasSuffix("*"), term.dropLast().filter({ $0.isLetter || $0.isNumber }).count < 3 {
                    place = .prefixTooShort
                } else if !quoted, !excluded, letters >= 2, term.allSatisfy(\.isLetter) {
                    let folded = term.lowercased()
                    let named = SearchPanelModifier.allCases.filter { $0.rawValue.hasPrefix(folded) }
                    if !named.isEmpty {
                        place = .modifierName(named, range: atCaret.range)
                    }
                }
                if !quoted, !excluded, caret == atCaret.range.upperBound {
                    lastTerm = (term, atCaret.range)
                }
            case .or:
                break
            }
        }
        return SearchTextReading(text: text, caret: caret, place: place, terms: terms, lastTerm: lastTerm, hasConversationFilter: hasIn)
    }

    /// A clause of the text and its UTF-16 range.
    struct Clause {
        /// What it is.
        let kind: ClauseKind
        /// Where it is.
        let range: Range<Int>
    }

    /// What a clause is.
    enum ClauseKind {
        /// A word or phrase: its text, whether `-` excludes it, whether it is quoted.
        case term(String, excluded: Bool, quoted: Bool)
        /// A modifier, its value so far, whether excluded.
        case modifier(SearchPanelModifier, value: String, excluded: Bool)
        /// A modifier Fabric does not have.
        case missing(SearchMissingModifier)
        /// Uppercase `OR`.
        case or
    }

    /// The clauses of `text`.
    static func clauses(of text: String) -> [Clause] {
        var clauses: [Clause] = []
        var current = ""
        var start = 0
        var offset = 0
        var quoted = false
        func close() {
            if !current.isEmpty {
                clauses.append(Clause(kind: kind(of: current), range: start..<offset))
            }
            current = ""
        }
        for character in text {
            let width = character.utf16.count
            if character == "\"" || character == "“" || character == "”" {
                quoted.toggle()
            }
            if character.isWhitespace, !quoted {
                close()
                offset += width
                start = offset
                continue
            }
            if current.isEmpty {
                start = offset
            }
            current.append(character)
            offset += width
        }
        close()
        return clauses
    }

    /// What `clause` is.
    static func kind(of clause: String) -> ClauseKind {
        if clause == "OR" {
            return .or
        }
        let excluded = clause.hasPrefix("-") && clause.count > 1
        let body = excluded ? String(clause.dropFirst()) : clause
        if let colon = body.firstIndex(of: ":"), colon != body.startIndex, !body.hasPrefix("\"") {
            let name = body[..<colon].lowercased()
            let value = String(body[body.index(after: colon)...])
            let folded = value.lowercased()
            switch name {
            case "to": return .missing(.to)
            case "creator": return .missing(.creator)
            case "is" where folded == "saved": return .missing(.isSaved)
            case "has" where folded == "star": return .missing(.hasStar)
            default:
                if let modifier = SearchPanelModifier(name: name) {
                    return .modifier(modifier, value: value, excluded: excluded)
                }
            }
        }
        let quoted = body.hasPrefix("\"") || body.hasPrefix("“")
        let term = quoted ? body.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”")) : body
        return .term(term, excluded: excluded, quoted: quoted)
    }
}

// MARK: Conversations and people (the directories; R12)

/// The conversations and people the panel lists for a text. The directories' matching is part B's; this only asks.
nonisolated package protocol SearchPanelDirectory: Sendable {
    /// The joined and invited conversations matching `text`, with their addresses, the directory's best first.
    func conversations(matching text: String) async -> [SearchPanelConversation]
    /// The people matching `text`, the directory's best first.
    func people(matching text: String) async -> [SearchPerson]
    /// The conversations of `rooms`, in that order (the recents).
    func conversations(of rooms: [RoomId]) async -> [SearchConversation]
}

/// The use signals R12 orders by: the times each conversation and person was last opened, newest first, up to ten each.
/// The store keeps no such facts yet; `NoSearchUse` answers none until the store step that adds them.
nonisolated package protocol SearchUseSignals: Sendable {
    /// The last openings of `rooms`.
    func openings(of rooms: [RoomId]) async -> [RoomId: [Date]]
    /// The last openings of the direct conversations with `people`.
    func openings(ofPeople people: [UserId]) async -> [UserId: [Date]]
}

/// No use known: R12 then orders by the name's beginning and alphabetically.
nonisolated package struct NoSearchUse: SearchUseSignals {
    /// No use.
    package init() {}

    /// None.
    package func openings(of rooms: [RoomId]) async -> [RoomId: [Date]] {
        [:]
    }

    /// None.
    package func openings(ofPeople people: [UserId]) async -> [UserId: [Date]] {
        [:]
    }
}

/// R12's order of conversations and people: a name that begins with the query before one where a later word begins with
/// it, before the rest the directory matched (by topic, address or members); then by use, with Slack's frecency (the
/// last ten openings, weighted 100, 80, 60, 40, 20, 10 and 0 for 4 hours, a day, 3 days, a week, a month, 90 days and
/// older); then alphabetically.
nonisolated package enum SearchNameOrder {
    /// The most openings counted per item.
    package static let openingsCounted = 10

    /// `items` in R12's order for `query`, named by `name`, used at `use`'s times, as of `now`.
    package static func ordered<Item>(_ items: [Item], query: String, name: (Item) -> String, use: (Item) -> [Date], now: Date) -> [Item] {
        let typed = SearchPanelRules.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let keyed = items.enumerated().map { offset, item in
            (item: item, offset: offset, tier: tier(of: name(item), query: typed), score: frecency(use(item), now: now), name: name(item))
        }
        return keyed.sorted { left, right in
            if left.tier != right.tier {
                return left.tier < right.tier
            }
            if left.score != right.score {
                return left.score > right.score
            }
            let byName = left.name.localizedStandardCompare(right.name)
            if byName != .orderedSame {
                return byName == .orderedAscending
            }
            return left.offset < right.offset
        }.map(\.item)
    }

    /// 0 when the name begins with the query, 1 when a later word does, 2 otherwise.
    static func tier(of name: String, query: String) -> Int {
        let folded = SearchPanelRules.fold(name).trimmingCharacters(in: CharacterSet(charactersIn: "#@"))
        guard !query.isEmpty else {
            return 0
        }
        let typed = query.trimmingCharacters(in: CharacterSet(charactersIn: "#@"))
        if folded.hasPrefix(typed) {
            return 0
        }
        let words = folded.split { !$0.isLetter && !$0.isNumber }
        return words.dropFirst().contains { $0.hasPrefix(typed) } ? 1 : 2
    }

    /// Slack's frecency of `openings` as of `now`.
    package static func frecency(_ openings: [Date], now: Date) -> Int {
        openings.sorted(by: >).prefix(openingsCounted).reduce(0) { total, opened in
            let age = now.timeIntervalSince(opened)
            let hour: TimeInterval = 3600
            let day = 24 * hour
            let weight =
                switch age {
                case ..<(4 * hour): 100
                case ..<day: 80
                case ..<(3 * day): 60
                case ..<(7 * day): 40
                case ..<(30 * day): 20
                case ..<(90 * day): 10
                default: 0
                }
            return total + weight
        }
    }
}

/// The directories as the store answers them today: conversations through the search describer, people through the
/// people directory; neither knows addresses yet, so `in:` writes the quoted name.
nonisolated package struct StoreSearchPanelDirectory: SearchPanelDirectory {
    /// The conversations' facts.
    private let describer: any SearchResultsDescribing
    /// The people directory.
    private let directory: DirectorySearch
    /// The most people asked for.
    package static let peopleAsked = 24

    /// A directory over `describer` and `directory`.
    package init(describer: any SearchResultsDescribing, directory: DirectorySearch) {
        self.describer = describer
        self.directory = directory
    }

    /// The joined and invited conversations matching `text`.
    package func conversations(matching text: String) async -> [SearchPanelConversation] {
        await describer.conversations(matching: text).filter { $0.membership != .other }.map { SearchPanelConversation($0, alias: nil) }
    }

    /// The people matching `text`, by their first display name.
    package func people(matching text: String) async -> [SearchPerson] {
        let found = (try? await directory.people(matching: UserText(text), limit: Self.peopleAsked)) ?? []
        return found.map { SearchPerson(user: $0.user, name: $0.displayNames.first?.revealForDisplay() ?? $0.user.rawValue) }
    }

    /// The conversations of `rooms`.
    package func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        await describer.conversations(of: rooms)
    }
}

// MARK: Recent searches (O6, V4)

/// The account's recent searches: up to five, newest first, sealed in the store as message text is. The store step that
/// keeps them is the lead's to give; `InMemoryRecentSearches` stands in until then.
nonisolated package protocol RecentSearchKeeping: Sendable {
    /// The recent searches, newest first, at most five.
    func recent() async -> [String]
    /// `query` was run: it becomes the newest (moved up if kept), the oldest beyond five goes.
    func remember(_ query: String) async
    /// `query` is removed.
    func forget(_ query: String) async
    /// Every recent search is removed (Clear, turning the setting off, signing out).
    func forgetAll() async
}

/// Recent searches held in memory only: what the store step will keep, without keeping it past the process. A lock,
/// not an actor, holds them, so signing out empties them at once (`forgetAllNow()`), before anything else can read them.
nonisolated package final class InMemoryRecentSearches: RecentSearchKeeping {
    /// The searches, newest first.
    private let kept: Mutex<[String]>

    /// `kept` kept, at most five.
    package init(_ kept: [String] = []) {
        self.kept = Mutex(Array(kept.prefix(SearchPanelRules.recentSearchLimit)))
    }

    /// Newest first.
    package func recent() async -> [String] {
        kept.withLock { $0 }
    }

    /// Keeps `query` first; an empty query is not kept.
    package func remember(_ query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        kept.withLock { kept in
            kept.removeAll { $0 == trimmed }
            kept.insert(trimmed, at: 0)
            kept = Array(kept.prefix(SearchPanelRules.recentSearchLimit))
        }
    }

    /// Removes `query`.
    package func forget(_ query: String) async {
        kept.withLock { $0.removeAll { $0 == query } }
    }

    /// Removes all.
    package func forgetAll() async {
        forgetAllNow()
    }

    /// Removes all at once (the account signed out).
    package func forgetAllNow() {
        kept.withLock { $0 = [] }
    }
}

// MARK: Message previews (the engine)

/// What a message preview asks: the field's query, whether its last term matches as a word's beginning (M16, O1), and how
/// many.
nonisolated package struct SearchPreviewRequest: Sendable, Hashable {
    /// The query as typed.
    package let text: String
    /// The plain terms.
    package let terms: [String]
    /// The term being typed, which matches as a word's beginning from its third letter.
    package let beginning: String?
    /// The most previews.
    package let limit: Int
    /// Now, on the window's clock, which the previews' times are relative to.
    package let now: Date

    /// A request of these parts.
    package init(text: String, terms: [String], beginning: String?, now: Date, limit: Int = SearchPanelRules.messageLimit) {
        self.text = text
        self.terms = terms
        self.beginning = beginning
        self.now = now
        self.limit = limit
    }
}

/// The best messages for a query while it is typed (S3 row 6). The new engine answers it; until then the stand-in asks
/// today's index for the plain terms.
nonisolated package protocol SearchMessagePreviewing: Sendable {
    /// Up to `request.limit` previews.
    func previews(_ request: SearchPreviewRequest) async -> [SearchMessagePreview]
}

/// No previews.
nonisolated package struct NoSearchPreviews: SearchMessagePreviewing {
    /// None.
    package init() {}

    /// None.
    package func previews(_ request: SearchPreviewRequest) async -> [SearchMessagePreview] {
        []
    }
}

/// Previews from today's index: the plain terms searched everywhere, the newest hits described as cards.
nonisolated package struct IndexSearchPreviews: SearchMessagePreviewing {
    /// Where the query runs: a session of the panel's own, so the results page's queries are never superseded by it.
    private let session: any SearchQuerying
    /// What describes the hits.
    private let describer: any SearchResultsDescribing

    /// Previews over `session`, described by `describer`.
    package init(session: any SearchQuerying, describer: any SearchResultsDescribing) {
        self.session = session
        self.describer = describer
    }

    /// The newest hits of the plain terms.
    package func previews(_ request: SearchPreviewRequest) async -> [SearchMessagePreview] {
        let text = request.terms.joined(separator: " ")
        guard !text.isEmpty else {
            return []
        }
        let query = SearchQuery(text: UserText(text), scope: .account, sequence: 0)
        guard case .page(let page) = try? await session.firstPage(query) else {
            return []
        }
        let hits = Array(page.hits.prefix(request.limit))
        let listing = await describer.listing(of: hits, sources: [:], query: text, scope: .everywhere, now: request.now)
        return listing.cards.map { card in
            SearchMessagePreview(
                event: card.hit.event, room: card.hit.room, sender: card.sender, context: card.context, time: card.time, body: card.hit.text.revealForDisplay(),
                marks: card.marks, thread: card.thread)
        }
    }
}
