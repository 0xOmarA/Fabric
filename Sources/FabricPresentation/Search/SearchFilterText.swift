package import FabricSearch
internal import Foundation

/// The results page's one seam onto the query language (Q9, S14): the field's text read as clauses by the query
/// language's parser (`SearchQueryParser`, each clause with its span), and each edit the filter row makes written
/// back as text, changing only the clause's own range so the rest of what was typed stays as it was. The edits are
/// this file's own until the query language's single-clause edit lands; the page calls nothing else.
///
/// ```swift
/// let text = SearchFilterText("pricing in:#product")
/// text.values(of: .from)                                   // []
/// text.adding(.from, "@sara:example.org").text           // "pricing in:#product from:@sara:example.org"
/// text.clearingFilters().text                             // "pricing"
/// ```
nonisolated package struct SearchFilterText: Sendable, Hashable {
    /// The field's text.
    package let text: String
    /// Its clauses in order.
    package let clauses: [SearchFilterClause]

    /// The clauses of `text` (Q1 to Q4: words, phrases, `-`, `name:value`; a name not in the table is a word).
    package init(_ text: String) {
        self.text = text
        clauses = Self.read(text)
    }

    /// The values of `modifier`'s clauses that hold (not excluded), in order.
    package func values(of modifier: SearchModifier) -> [String] {
        clauses.compactMap { clause in
            guard case .filter(modifier, let value) = clause.kind, !clause.excluded else {
                return nil
            }
            return value
        }
    }

    /// Whether a clause `modifier:value` holds.
    package func holds(_ modifier: SearchModifier, _ value: String) -> Bool {
        values(of: modifier).contains(value)
    }

    /// The plain terms that must match, as typed (no phrases, exclusions or filters): what a correction looks at (T1).
    package var words: [String] {
        clauses.compactMap { clause in
            guard case .words(let word) = clause.kind, !clause.excluded, !word.hasPrefix("\""), word != "OR" else {
                return nil
            }
            return word
        }
    }

    /// The words spelling help may correct: none when the query holds a filter or a quoted phrase, a careful query (T8);
    /// otherwise its plain terms, never a word's beginning (`deploym*`, T1) or an excluded word.
    package var correctableWords: [String] {
        let careful = clauses.contains { clause in
            switch clause.kind {
            case .filter: true
            case .words(let word): word.hasPrefix("\"")
            }
        }
        return careful ? [] : words.filter { !$0.hasSuffix("*") }
    }

    /// The text with each plain term `corrections` names replaced in its own range.
    package func correcting(_ corrections: [String: String]) -> SearchFilterText {
        var result = text
        for clause in clauses.reversed() {
            guard case .words(let word) = clause.kind, !clause.excluded, let fixed = corrections[word] else {
                continue
            }
            result.replaceSubrange(clause.range, with: fixed)
        }
        return SearchFilterText(result)
    }

    /// Whether any filter clause is in the text.
    package var hasFilters: Bool {
        clauses.contains { if case .filter = $0.kind { true } else { false } }
    }

    /// The text with `modifier:value` added after what is there.
    package func adding(_ modifier: SearchModifier, _ value: String) -> SearchFilterText {
        guard !holds(modifier, value) else {
            return self
        }
        let clause = "\(modifier.rawValue):\(Self.quoted(value))"
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return SearchFilterText(trimmed.isEmpty ? clause : "\(trimmed) \(clause)")
    }

    /// The text without the clauses `modifier:value`.
    package func removing(_ modifier: SearchModifier, _ value: String) -> SearchFilterText {
        removingClauses { clause in
            if case .filter(modifier, value) = clause.kind { !clause.excluded } else { false }
        }
    }

    /// The text without any `modifier` clause, excluded ones included.
    package func removingAll(_ modifier: SearchModifier) -> SearchFilterText {
        removingClauses { clause in
            if case .filter(modifier, _) = clause.kind { true } else { false }
        }
    }

    /// The text with the clause `modifier:value` given `other` as its value, in that clause's own range, so the rest of
    /// what was typed stays where it was (an unresolved filter's closest match, S7).
    package func replacingValue(_ modifier: SearchModifier, _ value: String, with other: String) -> SearchFilterText {
        guard let clause = clauses.first(where: { if case .filter(modifier, value) = $0.kind { !$0.excluded } else { false } }) else {
            return self
        }
        var result = text
        result.replaceSubrange(clause.range, with: "\(modifier.rawValue):\(Self.quoted(other))")
        return SearchFilterText(result)
    }

    /// The text with `modifier`'s clauses replaced by one `modifier:value` (dates: one `after:` at a time).
    package func replacing(_ modifier: SearchModifier, with value: String) -> SearchFilterText {
        removingAll(modifier).adding(modifier, value)
    }

    /// The text with every filter clause removed and the words kept (Clear Filters).
    package func clearingFilters() -> SearchFilterText {
        removingClauses { clause in
            if case .filter = clause.kind { true } else { false }
        }
    }

    /// The text without the clauses `drop` picks: each clause's own range goes with the spaces before it, so the words
    /// typed keep their order and spacing.
    private func removingClauses(_ drop: (SearchFilterClause) -> Bool) -> SearchFilterText {
        var result = text
        for clause in clauses.reversed() where drop(clause) {
            var lower = clause.range.lowerBound
            while lower > result.startIndex, result[result.index(before: lower)].isWhitespace {
                lower = result.index(before: lower)
            }
            var upper = clause.range.upperBound
            if lower == result.startIndex {
                while upper < result.endIndex, result[upper].isWhitespace {
                    upper = result.index(after: upper)
                }
            }
            result.removeSubrange(lower..<upper)
        }
        return SearchFilterText(result)
    }

    /// `value` as a clause writes it: quoted when it holds a space or a quote mark is not in it.
    private static func quoted(_ value: String) -> String {
        value.contains(where: \.isWhitespace) && !value.contains("\"") ? "\"\(value)\"" : value
    }

    /// The clauses of `text` as the parser reads them, every group's clauses in order (OR groups are kept as their
    /// clauses: the row reads which filters are written, not how they combine). Only spans and modifiers are read
    /// here, never what a date means, so the date context is fixed.
    private static func read(_ text: String) -> [SearchFilterClause] {
        let parsed = SearchQueryParser.parse(text, dates: QueryDateContext(now: Date(timeIntervalSince1970: 0), timeZone: .gmt))
        return parsed.indexedClauses.compactMap { _, clause in
            let utf16 = text.utf16
            guard clause.span.start >= 0, clause.span.end <= utf16.count else {
                return nil
            }
            let lower = String.Index(utf16Offset: clause.span.start, in: text)
            let upper = String.Index(utf16Offset: clause.span.end, in: text)
            let kind: SearchFilterClauseKind
            switch clause.body {
            case .word(let word): kind = .words(word)
            case .prefix(let start): kind = .words("\(start)*")
            case .phrase(let phrase): kind = .words("\"\(phrase)\"")
            case .filter(let filter): kind = .filter(filter.modifier, value(of: text[lower..<upper]))
            }
            return SearchFilterClause(kind: kind, excluded: clause.excluded, range: lower..<upper)
        }
    }

    /// A filter clause's value as typed: after the first colon, unquoted.
    private static func value(of clause: Substring) -> String {
        guard let colon = clause.firstIndex(of: ":") else {
            return String(clause)
        }
        var value = String(clause[clause.index(after: colon)...])
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }
}

/// One clause of the text.
nonisolated package struct SearchFilterClause: Sendable, Hashable {
    /// What it is.
    package let kind: SearchFilterClauseKind
    /// Whether a `-` excludes it (Q2).
    package let excluded: Bool
    /// Its range in the text.
    package let range: Range<String.Index>
}

/// A clause's kind.
nonisolated package enum SearchFilterClauseKind: Sendable, Hashable {
    /// A term or a phrase.
    case words(String)
    /// A modifier and its value, unquoted.
    case filter(SearchModifier, String)
}
