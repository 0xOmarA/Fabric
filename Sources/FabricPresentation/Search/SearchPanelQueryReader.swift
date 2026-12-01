package import FabricSearch
internal import FabricCore
internal import Foundation

/// The query language's reading of the field for the new suggestions panel (part F: `SearchQueryParser` and
/// `QueryTypingOffers`, search spec 2.4, S2 to S9): the clause at the caret, the plain terms and whether a conversation
/// filter is written are read by the parser the results page runs, so what the panel offers is what the page runs.
///
/// ```swift
/// feeds.reader = SearchPanelQueryReader { QueryDateContext(now: now(), timeZone: .autoupdatingCurrent) }
/// let reading = feeds.reader.read("budget from:av", caret: 14)   // .modifierValue(.from, value: "av", range: 7..<14)
/// ```
nonisolated package struct SearchPanelQueryReader: SearchTextReader {
    /// Today and the time zone dates are read in, as the page reads them.
    private let dates: @Sendable () -> QueryDateContext

    /// A reader whose dates are read in `dates`.
    package init(dates: @escaping @Sendable () -> QueryDateContext) {
        self.dates = dates
    }

    /// `text` read with the caret at `caret` (UTF-16).
    package func read(_ text: String, caret: Int) -> SearchTextReading {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return SearchTextReading(text: text, caret: caret, place: .nothing, terms: [], lastTerm: nil, hasConversationFilter: false)
        }
        let context = dates()
        let query = SearchQueryParser.parse(text, dates: context)
        let offers = QueryTypingOffers.at(caret: caret, in: text, dates: context)
        let clauses = query.indexedClauses.map(\.clause)
        let atCaret = clauses.first { $0.span.start < caret && caret <= $0.span.end }
        let place: SearchCaretPlace
        if let clause = atCaret, caret == clause.span.end,
            case .filter(.inConversation(.roomID(let id))) = clause.body, (try? RoomId(id)) != nil
        {
            place = .words
        } else if let clause = atCaret, caret == clause.span.end,
            case .filter(.date(_, let date)) = clause.body, date.interval == nil, let value = offers.values?.typed
        {
            place = .unreadableDate(value.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”")))
        } else {
            place = Self.place(offers: offers, clause: atCaret)
        }
        let lastTerm: (text: String, range: Range<Int>)? =
            if let term = offers.term, !term.excluded, caret == term.span.end { (term.text, term.span.start..<term.span.end) } else { nil }
        return SearchTextReading(
            text: text, caret: caret, place: place, terms: clauses.compactMap(Self.term(of:)), lastTerm: lastTerm,
            hasConversationFilter: clauses.contains(where: Self.namesAConversation),
            unreadableDateRanges: clauses.compactMap { clause in
                guard case .filter(.date(_, let date)) = clause.body, date.interval == nil else { return nil }
                return clause.span.start..<clause.span.end
            })
    }

    /// Where the caret is, from the offers at it: a sentence's clause first (a modifier Fabric does not have, a prefix
    /// too short), then a modifier's value being typed, then modifier names the word begins, else words.
    static func place(offers: QueryTypingOffers, clause: SearchClause?) -> SearchCaretPlace {
        switch offers.note {
        case .unsupported(let modifier)?:
            return .missing(missing(modifier))
        case .prefixTooShort?:
            return .prefixTooShort
        case nil:
            break
        }
        if let values = offers.values, let modifier = SearchPanelModifier(rawValue: values.modifier.rawValue) {
            let start = clause?.span.start ?? values.valueSpan.start
            return .modifierValue(modifier, value: values.typed, range: start..<max(values.valueSpan.end, start))
        }
        let named = offers.modifierNames.compactMap { SearchPanelModifier(rawValue: $0.modifier.rawValue) }
        if let span = offers.modifierNames.first?.completion.replacing, !named.isEmpty {
            return .modifierName(named, range: span.start..<span.end)
        }
        return .words
    }

    /// The panel's name of a modifier Fabric does not have.
    static func missing(_ modifier: UnsupportedModifier) -> SearchMissingModifier {
        switch modifier {
        case .to: .to
        case .creator: .creator
        case .isSaved: .isSaved
        case .hasStar: .hasStar
        }
    }

    /// The plain term `clause` searches for: a word, a phrase without its quotes, a prefix without its star; none for an
    /// excluded clause or a filter.
    static func term(of clause: SearchClause) -> String? {
        guard !clause.excluded else {
            return nil
        }
        switch clause.body {
        case .word(let word): return word
        case .prefix(let prefix): return prefix
        case .phrase(let phrase): return phrase
        case .filter: return nil
        }
    }

    /// Whether `clause` is an `in:` filter.
    static func namesAConversation(_ clause: SearchClause) -> Bool {
        if case .filter(.inConversation) = clause.body { true } else { false }
    }
}
