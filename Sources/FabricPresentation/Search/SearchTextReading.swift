package import FabricSearch
internal import FabricCore
internal import Foundation

extension SearchTextReading {
    /// Derive both suggestions and their replacement ranges from the same parse as the results page.
    package init(text: String, caret: Int, dates: QueryDateContext) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            self.init(text: text, caret: caret, place: .nothing, terms: [], lastTermRange: nil, hasConversationFilter: false, unreadableDateRanges: [])
            return
        }
        let query = SearchQueryParser.parse(text, dates: dates)
        var terms: [String] = []
        var hasConversation = false
        var unreadable: [Range<Int>] = []
        var current: SearchClause?
        let offset = min(caret, text.utf16.count)
        for group in query.groups {
            for clause in group.clauses {
                if clause.span.start < offset, offset <= clause.span.end { current = clause }
                switch clause.body {
                case .word(let term), .phrase(let term), .prefix(let term):
                    if !clause.excluded { terms.append(term) }
                case .filter(.inConversation):
                    hasConversation = true
                case .filter(.date(_, let date)) where date.interval == nil:
                    unreadable.append(clause.span.start..<clause.span.end)
                case .filter:
                    break
                }
            }
        }
        let (place, last) = current.map { Self.position(in: query, clause: $0, caret: offset) } ?? (.words, nil)
        self.init(text: text, caret: caret, place: place, terms: terms, lastTermRange: last, hasConversationFilter: hasConversation, unreadableDateRanges: unreadable)
    }

    private static func position(in query: ParsedSearchQuery, clause: SearchClause, caret: Int) -> (SearchCaretPlace, Range<Int>?) {
        let span = clause.span
        let start = span.start + (clause.excluded ? 1 : 0)
        let typed = QueryTextSpan(start: start, end: caret).slice(of: query.text)
        let atEnd = caret == span.end
        let modifier = SearchModifier.typedValue(in: typed)
        let last: Range<Int>? =
            if atEnd, !clause.excluded, case .word = clause.body, modifier == nil { span.start..<span.end } else { nil }

        if atEnd, case .filter(.inConversation(.roomID(let id))) = clause.body, (try? RoomId(id)) != nil {
            return (.words, nil)
        }
        if atEnd, case .filter(.date(_, let date)) = clause.body, date.interval == nil, let modifier {
            return (.unreadableDate(modifier.value.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))), nil)
        }
        for diagnostic in query.diagnostics where diagnostic.span == span {
            switch diagnostic.kind {
            case .unsupportedModifier(let name): return (.missing(name), last)
            case .prefixTooShort: return (.prefixTooShort, last)
            default: continue
            }
        }
        if let modifier {
            return (.modifierValue(modifier.name, value: modifier.value, range: span.start..<span.end), nil)
        }
        if atEnd, case .word = clause.body, !typed.contains(":"), typed.unicodeScalars.count >= 2 {
            let names = SearchModifier.beginning(with: typed)
            if !names.isEmpty { return (.modifierName(names, range: start..<span.end), last) }
        }
        return (.words, last)
    }
}
