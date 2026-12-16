package import FabricSearch
internal import Foundation

/// Editing uses the parser's clause boundaries. Keep the original spelling and spacing
/// of the rest of the field, including aliases, quoted phrases and localized dates.
nonisolated package struct SearchFilterText: Sendable, Hashable {
    /// The field's text.
    package let text: String
    /// Its clauses in order.
    package let clauses: [SearchFilterClause]

    private let insertion: String.Index?

    package init(_ text: String) {
        self.text = text
        let parsed = SearchQueryParser.parse(text, dates: QueryDateContext(now: Date(timeIntervalSince1970: 0), timeZone: .gmt))
        clauses = Self.read(parsed)

        // Appending inside an unfinished phrase turns a filter into literal words.
        // A dangling OR would silently join the new filter to the previous group.
        if let open = parsed.diagnostics.last(where: { $0.kind == .unclosedQuote }) {
            let group = parsed.groups.last { $0.span.start <= open.span.start && open.span.start < $0.span.end }
            insertion = String.Index(utf16Offset: group?.span.start ?? open.span.start, in: text)
        } else if let end = parsed.groups.last?.span.end,
            parsed.diagnostics.contains(where: { $0.kind == .danglingOr && $0.span.start >= end }) {
            insertion = String.Index(utf16Offset: end, in: text)
        } else {
            insertion = nil
        }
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
        if let insertion {
            let start = text[..<insertion]
            let end = text[insertion...]
            let before = start.last.map { $0.isWhitespace ? "" : " " } ?? ""
            let after = end.first.map { $0.isWhitespace ? "" : " " } ?? ""
            return SearchFilterText("\(start)\(before)\(clause)\(after)\(end)")
        }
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
        let end = clause.range.upperBound
        let separator = end < text.endIndex && !text[end].isWhitespace ? " " : ""
        result.replaceSubrange(clause.range, with: "\(modifier.rawValue):\(Self.quoted(other))\(separator)")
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
        // Remove adjacent alternatives together. Take the separator on the left if a
        // sibling remains there, otherwise take the one on the right.
        var first = clauses.endIndex
        while first > 0 {
            first -= 1
            guard drop(clauses[first]) else { continue }
            let last = first
            while first > 0, clauses[first].alternative, drop(clauses[first - 1]) { first -= 1 }

            var lower = clauses[first].range.lowerBound
            var upper = clauses[last].range.upperBound
            if first > 0, clauses[first].alternative {
                lower = clauses[first - 1].range.upperBound
            } else if last + 1 < clauses.count, clauses[last + 1].alternative {
                upper = clauses[last + 1].range.lowerBound
            } else {
                while lower > result.startIndex, result[result.index(before: lower)].isWhitespace {
                    lower = result.index(before: lower)
                }
                if lower == result.startIndex {
                    while upper < result.endIndex, result[upper].isWhitespace {
                        upper = result.index(after: upper)
                    }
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
    private static func read(_ parsed: ParsedSearchQuery) -> [SearchFilterClause] {
        let text = parsed.text
        return parsed.indexedClauses.compactMap { index, clause in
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
            return SearchFilterClause(kind: kind, excluded: clause.excluded, alternative: index.position > 0, range: lower..<upper)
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
    fileprivate let alternative: Bool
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
