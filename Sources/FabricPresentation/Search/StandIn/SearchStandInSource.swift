internal import FabricSearch
internal import FabricCore
internal import Foundation

/// A deterministic `SearchResultsSource` over a small in-memory corpus, for tests and renders of the results page until
/// the engine (part C) implements the protocol. It is never the app's source.
///
/// It reads the query as `SearchFilterText` does, matches whole words, folded for case and accents, and their plain
/// English forms either way round (`price`, `prices`, `pricing`; never the inside of a word), applies `from:`, `in:`,
/// `with:`, `mentions:`, `before:`, `after:`, `on:`, `has:`, `is:` and `type:`, and orders by a simple relevance (the
/// weakest term's grade, then newer), newest or oldest; the three sorts list the same messages (R2). Its corrections
/// are the corpus's.
///
/// ```swift
/// let source = SearchStandInSource(corpus: try .company(today: now, calendar: calendar))
/// let page = try await source.page(SearchPageRequest(text: "pricing", kind: .messages, sort: .relevance))
/// ```
nonisolated package struct SearchStandInSource: SearchResultsSource {
    /// The corpus searched.
    package let corpus: SearchStandInCorpus
    /// Runs before each page and count is answered: a test holds an answer here or fails it.
    private let before: @Sendable (SearchPageRequest) async throws(SearchPageFailure) -> Void
    /// The orders it honours: all three unless a test says fewer, as an engine that cannot rank would.
    private let honoured: [SearchPageSort]
    /// The toggles and popovers it honours: every one unless a test says fewer, as today's engine would.
    private let honouredFilters: SearchHonouredFilters

    /// A source over `corpus`, running `before` ahead of each page and count.
    package init(
        corpus: SearchStandInCorpus, sorts: [SearchPageSort] = SearchPageSort.allCases, filters: SearchHonouredFilters = .every,
        before: @escaping @Sendable (SearchPageRequest) async throws(SearchPageFailure) -> Void = { _ in }
    ) {
        self.corpus = corpus
        honoured = sorts
        honouredFilters = filters
        self.before = before
    }

    /// The orders it honours.
    package func sorts() async -> [SearchPageSort] {
        honoured
    }

    /// The toggles and popovers it honours.
    package func filters() async -> SearchHonouredFilters {
        honouredFilters
    }

    /// One page of `request`.
    package func page(_ request: SearchPageRequest) async throws(SearchPageFailure) -> SearchResultsPage {
        try await before(request)
        let query = StandInQuery(request.text, corpus: corpus)
        guard query.unresolved.isEmpty else {
            return SearchResultsPage(items: [], unresolved: query.unresolved)
        }
        let all = items(of: request.kind, query: query, sort: request.sort)
        var offset = 0
        if let cursor = request.cursor {
            guard let start = Self.offset(of: cursor, for: request) else {
                throw .cursorExpired
            }
            offset = start
        }
        let end = min(offset + request.pageSize, all.count)
        let slice = offset < end ? Array(all[offset..<end]) : []
        let next = end < all.count ? Self.cursor(at: end, for: request) : nil
        return SearchResultsPage(items: slice, ranked: corpus.ranked, next: next)
    }

    /// Every kind's count for `request`'s text.
    package func counts(_ request: SearchPageRequest) async throws(SearchPageFailure) -> [SearchResultKind: SearchCount] {
        try await before(request)
        let query = StandInQuery(request.text, corpus: corpus)
        return Dictionary(
            uniqueKeysWithValues: SearchResultKind.allCases.map { kind in
                (kind, SearchCount.exact(query.unresolved.isEmpty ? items(of: kind, query: query, sort: .newest).count : 0))
            })
    }

    /// The corpus's correction of `term`.
    package func corrections(of term: String) async -> [String] {
        corpus.corrections[term.lowercased()].map { [$0] } ?? []
    }

    /// The people or conversations a popover offers for `typed`, the recent ones first.
    package func values(of facet: SearchFilterFacet, typed: String, for request: SearchPageRequest) async -> [SearchFacetValue] {
        let wanted = StandInWords.folded(typed.trimmingCharacters(in: .whitespaces))
        let keep: (String) -> Bool = { name in
            let folded = StandInWords.folded(name)
            return wanted.isEmpty || folded.hasPrefix(wanted) || folded.split(whereSeparator: { $0 == " " || $0 == "-" }).contains { $0.hasPrefix(wanted) }
        }
        let ordered = { (values: [SearchFacetValue]) in values.filter(\.recent) + values.filter { !$0.recent } }
        switch facet {
        case .people:
            return ordered(
                corpus.people.filter { keep($0.name) }
                    .map { SearchFacetValue(value: $0.user.rawValue, name: $0.name, mark: .person($0.user), recent: $0.recent) })
        case .conversations:
            return ordered(corpus.rooms.filter { keep($0.name) }.map { SearchFacetValue(value: $0.clause, name: $0.shownName, mark: .room($0.mark), recent: $0.recent) })
        }
    }

    /// Every item of `kind` matching `query`, in `sort`.
    private func items(of kind: SearchResultKind, query: StandInQuery, sort: SearchPageSort) -> [SearchResultItem] {
        switch kind {
        case .messages:
            let hits = corpus.messages.indices.compactMap { index in
                query.match(corpus.messages[index], words: corpus.words[index]).map { (message: corpus.messages[index], match: $0) }
            }
            return Self.ordered(hits, sort: sort) { ($0.message, $0.match.score) }.map { .message(corpus.result(of: $0.message, match: $0.match)) }
        case .files:
            let hits = corpus.messages.flatMap { message in
                message.files.compactMap { file -> (message: SearchStandInMessage, match: StandInMatch, file: SearchAttachment)? in
                    guard query.passesFilters(message), let match = query.matchWords(in: file.name) else {
                        return nil
                    }
                    return (message, match, file)
                }
            }
            return Self.ordered(hits, sort: sort) { ($0.message, $0.match.score) }.map { hit in
                .file(
                    SearchFileHit(
                        event: hit.message.event, room: hit.message.room, file: hit.file, sender: corpus.sender(of: hit.message.sender),
                        roomName: corpus.room(hit.message.room)?.shownName ?? "", sent: hit.message.sent, matches: hit.match.spans))
            }
        case .conversations:
            guard !query.hasFilters else {
                return []
            }
            return corpus.rooms.compactMap { room in
                query.matchWords(in: room.name).map { .conversation(SearchConversationHit(conversation: room.conversation, matches: $0.spans)) }
            }
        case .people:
            guard !query.hasFilters else {
                return []
            }
            return corpus.people.compactMap { person in
                query.matchWords(in: person.name).map { .person(SearchPersonHit(user: person.user, name: person.name, direct: person.direct, matches: $0.spans)) }
            }
        }
    }

    /// `hits` in `sort`, each read as its message and score by `facts`: the same members whatever the sort (R2).
    private static func ordered<Hit>(_ hits: [Hit], sort: SearchPageSort, facts: (Hit) -> (SearchStandInMessage, Double)) -> [Hit] {
        hits.sorted { leftHit, rightHit in
            let (left, leftScore) = facts(leftHit)
            let (right, rightScore) = facts(rightHit)
            let newer = (left.sent, left.event.rawValue) > (right.sent, right.event.rawValue)
            switch sort {
            case .newest: return newer
            case .oldest: return (left.sent, left.event.rawValue) < (right.sent, right.event.rawValue)
            case .relevance: return leftScore != rightScore ? leftScore > rightScore : newer
            }
        }
    }

    /// The cursor of the item at `offset` of `request`.
    private static func cursor(at offset: Int, for request: SearchPageRequest) -> SearchPageCursor {
        SearchPageCursor("\(offset)|\(request.kind)|\(request.sort)|\(request.text)")
    }

    /// The offset `cursor` holds, when it was made for `request`.
    private static func offset(of cursor: SearchPageCursor, for request: SearchPageRequest) -> Int? {
        let parts = cursor.token.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4, let offset = Int(parts[0]), parts[1] == "\(request.kind)", parts[2] == "\(request.sort)", parts[3] == request.text else {
            return nil
        }
        return offset
    }
}

/// A match of one document.
nonisolated struct StandInMatch: Equatable {
    /// The matched spans.
    let spans: [SearchMatchSpan]
    /// How well it matched: the weakest term's grade.
    let score: Double
}

/// The query as the stand-in reads it.
nonisolated struct StandInQuery {
    /// The words that must all match, folded.
    let words: [String]
    /// The words typed with `*`, which match a word's beginning (three letters or more, M15).
    let prefixes: Set<String>
    /// The words that must not match.
    let excluded: [String]
    /// The filter clauses that hold.
    let filters: [(SearchModifier, String)]
    /// The excluded filter clauses.
    let excludedFilters: [(SearchModifier, String)]
    /// Filters naming nothing.
    let unresolved: [SearchUnresolvedFilter]
    /// The corpus.
    let corpus: SearchStandInCorpus

    /// `text` read against `corpus`.
    init(_ text: String, corpus: SearchStandInCorpus) {
        self.corpus = corpus
        var words: [String] = []
        var prefixes: Set<String> = []
        var excluded: [String] = []
        var filters: [(SearchModifier, String)] = []
        var excludedFilters: [(SearchModifier, String)] = []
        for clause in SearchFilterText(text).clauses {
            switch clause.kind {
            case .words(let raw):
                guard raw != "OR" else {
                    continue
                }
                let parts = StandInWords.words(in: raw.replacingOccurrences(of: "\"", with: "")).map(\.folded)
                if clause.excluded { excluded += parts } else { words += parts }
                if raw.hasSuffix("*"), !clause.excluded, let last = parts.last, last.count >= 3 {
                    prefixes.insert(last)
                }
            case .filter(let modifier, let value):
                if clause.excluded { excludedFilters.append((modifier, value)) } else { filters.append((modifier, value)) }
            }
        }
        self.words = words
        self.prefixes = prefixes
        self.excluded = excluded
        self.filters = filters
        self.excludedFilters = excludedFilters
        unresolved = filters.compactMap { modifier, value in
            switch modifier {
            case .from, .with, .mentions:
                return corpus.person(named: value) == nil ? SearchUnresolvedFilter(modifier: modifier, value: value, candidates: corpus.closestPeople(to: value)) : nil
            case .in:
                return corpus.roomMatching(value) == nil ? SearchUnresolvedFilter(modifier: modifier, value: value, candidates: []) : nil
            case .before, .after, .on:
                return corpus.day(value) == nil ? SearchUnresolvedFilter(modifier: modifier, value: value, candidates: []) : nil
            case .during, .has, .hasmy, .is, .type:
                return nil
            }
        }
    }

    /// Whether any filter clause is in the query.
    var hasFilters: Bool {
        !filters.isEmpty || !excludedFilters.isEmpty
    }

    /// `message`'s match, its words read once as `found`, when its words and filters hold; filters alone list every
    /// message they keep.
    func match(_ message: SearchStandInMessage, words found: [StandInWords.Word]) -> StandInMatch? {
        guard passesFilters(message) else {
            return nil
        }
        if words.isEmpty {
            return hasFilters ? StandInMatch(spans: [], score: 0) : nil
        }
        return matchWords(found)
    }

    /// The match of every word in `text`, none of the excluded ones present.
    func matchWords(in text: String) -> StandInMatch? {
        matchWords(StandInWords.words(in: text))
    }

    /// The match of every word among `found`, none of the excluded ones present.
    func matchWords(_ found: [StandInWords.Word]) -> StandInMatch? {
        guard !words.isEmpty else {
            return nil
        }
        var spans: [SearchMatchSpan] = []
        var weakest = SearchMatchGrade.accented
        for term in words {
            var best: SearchMatchGrade?
            for word in found {
                let grade: SearchMatchGrade
                if word.folded == term {
                    grade = word.lowered == term ? .accented : .folded
                } else if StandInWords.isForm(word.folded, of: term) {
                    grade = .form
                } else if prefixes.contains(term), word.folded.hasPrefix(term) {
                    grade = .beginning
                } else {
                    continue
                }
                spans.append(SearchMatchSpan(word.range, grade: grade))
                best = max(best ?? grade, grade)
            }
            guard let best else {
                return nil
            }
            weakest = min(weakest, best)
        }
        for term in excluded where found.contains(where: { $0.folded == term || StandInWords.isForm($0.folded, of: term) }) {
            return nil
        }
        var seen = Set<Range<Int>>()
        let ordered = spans.sorted { ($0.range.lowerBound, $1.grade) < ($1.range.lowerBound, $0.grade) }.filter { seen.insert($0.range).inserted }
        return StandInMatch(spans: ordered, score: Double(weakest.rawValue))
    }

    /// Whether `message` passes every filter: repeated person and conversation filters OR (Q5), the rest AND.
    func passesFilters(_ message: SearchStandInMessage) -> Bool {
        let groups = Dictionary(grouping: filters, by: { $0.0 })
        for (modifier, clauses) in groups {
            let values = clauses.map(\.1)
            switch modifier {
            case .from, .in, .with, .mentions, .type:
                guard values.contains(where: { holds(modifier, $0, message) }) else {
                    return false
                }
            case .before, .after, .on, .during, .has, .hasmy, .is:
                guard values.allSatisfy({ holds(modifier, $0, message) }) else {
                    return false
                }
            }
        }
        return !excludedFilters.contains { holds($0.0, $0.1, message) }
    }

    /// Whether `modifier:value` holds for `message`.
    private func holds(_ modifier: SearchModifier, _ value: String, _ message: SearchStandInMessage) -> Bool {
        switch modifier {
        case .from:
            return corpus.person(named: value)?.user == message.sender
        case .in:
            return corpus.roomMatching(value)?.room == message.room
        case .with:
            guard let person = corpus.person(named: value) else {
                return false
            }
            return corpus.room(message.room)?.direct == person.user
        case .mentions:
            guard let person = corpus.person(named: value) else {
                return false
            }
            return message.mentions.contains(person.user)
        case .before, .after, .on:
            guard let day = corpus.day(value) else {
                return false
            }
            let start = corpus.calendar.startOfDay(for: day)
            let end = corpus.calendar.date(byAdding: .day, value: 1, to: start) ?? start
            switch modifier {
            case .before: return message.sent < start
            case .after: return message.sent >= end
            default: return message.sent >= start && message.sent < end
            }
        case .during, .hasmy:
            return false
        case .has:
            switch value.lowercased() {
            case "link": return message.kinds.contains(.link)
            case "file": return message.kinds.contains(.file)
            case "image": return message.kinds.contains(.image)
            case "pin": return message.kinds.contains(.pin)
            case "reaction": return message.kinds.contains(.reaction)
            default: return false
            }
        case .is:
            switch value.lowercased() {
            case "thread": return message.kinds.contains(.thread)
            case "dm": return message.kinds.contains(.direct)
            default: return false
            }
        case .type:
            return message.files.contains { $0.kind == (value.lowercased() == "images" ? .visual : .document) }
        }
    }
}

/// Words as the stand-in reads them.
nonisolated enum StandInWords {
    /// A word of a text: lowercased, folded, and its UTF-16 range.
    struct Word {
        /// Lowercased.
        let lowered: String
        /// Lowercased and without accents.
        let folded: String
        /// Its range.
        let range: Range<Int>
    }

    /// The words of `text`: runs of letters and digits.
    static func words(in text: String) -> [Word] {
        let units = Array(text.utf16)
        let string = text as NSString
        var result: [Word] = []
        var index = 0
        let isLetter: (Int) -> Bool = { at in
            guard let scalar = Unicode.Scalar(units[at]) else {
                return false
            }
            return CharacterSet.alphanumerics.contains(scalar)
        }
        while index < units.count {
            guard isLetter(index) else {
                index += 1
                continue
            }
            let start = index
            while index < units.count, isLetter(index) {
                index += 1
            }
            let word = string.substring(with: NSRange(location: start, length: index - start)).lowercased()
            result.append(Word(lowered: word, folded: folded(word), range: start..<index))
        }
        return result
    }

    /// `text` lowercased without accents.
    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    /// Whether `word` is another English form of `term`, either way round: a plural, a past or an -ing form, or two
    /// forms of one stem (M12's simplest cases). Never a word that only contains the term.
    static func isForm(_ word: String, of term: String) -> Bool {
        !stems(of: word).isDisjoint(with: stems(of: term))
    }

    /// The stems a word may have: itself, and itself less one ending, with and without a final "e".
    private static func stems(of word: String) -> Set<String> {
        var stems: Set<String> = [word]
        for ending in ["s", "es", "ed", "ing"] where word.hasSuffix(ending) && word.count > ending.count + 2 {
            let stem = String(word.dropLast(ending.count))
            stems.insert(stem)
            stems.insert(stem + "e")
        }
        if word.hasSuffix("e") {
            stems.insert(String(word.dropLast()))
        }
        return stems
    }
}
