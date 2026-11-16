package import Foundation

/// A query as the person typed it, read by the search language (search spec rule 2): the one reading the engine,
/// the window and the `search_messages` tool share.
///
/// The query is an AND of groups; a group is an OR of one or more clauses joined by `OR` (Q1). Every clause keeps
/// the stretch of the typed text it came from, so the window can rewrite one clause and leave the rest as typed.
/// Nothing here is engine syntax: words, phrases and values are the person's own characters (Q7).
///
/// ```swift
/// let query = SearchQueryParser.parse("budget OR finance -report from:@ann", dates: context)
/// query.groups.count            // 3: (budget OR finance), -report, from:@ann
/// ```
package struct ParsedSearchQuery: Sendable, Hashable {
    /// The text that was parsed.
    package let text: String
    /// The clauses, AND of groups, each group an OR of its clauses, in the order typed.
    package let groups: [SearchClauseGroup]
    /// What the parser read differently from the plain grammar, or could not use, in the order found.
    package let diagnostics: [SearchDiagnostic]

    /// A parsed query.
    package init(text: String, groups: [SearchClauseGroup], diagnostics: [SearchDiagnostic]) {
        self.text = text
        self.groups = groups
        self.diagnostics = diagnostics
    }

    /// The query's meaning without where each clause stood in the text: two texts that read the same have equal
    /// meanings (the canonical text's round trip compares these).
    package var meaning: [[SearchClauseMeaning]] {
        groups.map { $0.clauses.map(\.meaning) }
    }

    /// Every clause with its place, in the order typed.
    package var indexedClauses: [(index: SearchClauseIndex, clause: SearchClause)] {
        groups.enumerated().flatMap { group, element in
            element.clauses.enumerated().map { position, clause in
                (SearchClauseIndex(group: group, position: position), clause)
            }
        }
    }

    /// The clause at `index`, or nil when the query has no such clause.
    package func clause(at index: SearchClauseIndex) -> SearchClause? {
        guard groups.indices.contains(index.group), groups[index.group].clauses.indices.contains(index.position) else {
            return nil
        }
        return groups[index.group].clauses[index.position]
    }

    /// Whether the query holds nothing to search for.
    package var isEmpty: Bool { groups.isEmpty }
}

/// The place of one clause: its group and its position in the group.
package struct SearchClauseIndex: Sendable, Hashable, Comparable {
    /// The group, counted from the start of the query.
    package let group: Int
    /// The clause's position in its group (0 unless the group is an OR).
    package let position: Int

    /// A clause's place.
    package init(group: Int, position: Int) {
        self.group = group
        self.position = position
    }

    /// Text order.
    package static func < (lhs: SearchClauseIndex, rhs: SearchClauseIndex) -> Bool {
        (lhs.group, lhs.position) < (rhs.group, rhs.position)
    }
}

/// Clauses joined by `OR`: a message matches the group when it matches any of them (Q1). Most groups hold one
/// clause.
package struct SearchClauseGroup: Sendable, Hashable {
    /// The clauses, at least one, in the order typed.
    package let clauses: [SearchClause]

    /// A group.
    package init(clauses: [SearchClause]) {
        self.clauses = clauses
    }

    /// The text from the first clause's start to the last clause's end.
    package var span: QueryTextSpan {
        QueryTextSpan(start: clauses.first?.span.start ?? 0, end: clauses.last?.span.end ?? 0)
    }
}

/// One clause and the stretch of text it came from.
package struct SearchClause: Sendable, Hashable {
    /// What the clause means.
    package let meaning: SearchClauseMeaning
    /// Where it stood in the typed text, from its `-` (if any) to its last character (a closing quote included).
    package let span: QueryTextSpan

    /// A clause.
    package init(meaning: SearchClauseMeaning, span: QueryTextSpan) {
        self.meaning = meaning
        self.span = span
    }

    /// Whether a leading `-` excludes what the clause names (Q2).
    package var excluded: Bool { meaning.excluded }
    /// What the clause names.
    package var body: SearchClauseBody { meaning.body }
}

/// What a clause means, without its place in the text.
package struct SearchClauseMeaning: Sendable, Hashable {
    /// Whether a leading `-` excludes what the body names (Q2).
    package let excluded: Bool
    /// What the clause names.
    package let body: SearchClauseBody

    /// A meaning.
    package init(excluded: Bool, body: SearchClauseBody) {
        self.excluded = excluded
        self.body = body
    }
}

/// What one clause names.
package enum SearchClauseBody: Sendable, Hashable {
    /// A word, as typed (M9): also everything the language reads as plain text, such as `10:30`, `note:`, an
    /// unknown modifier (Q4), a modifier Fabric does not have (Q13) and a prefix with too few letters (M15).
    case word(String)
    /// The beginning of a word: the text before a trailing `*` (M15), at least three scalars, or one in CJK.
    case prefix(String)
    /// The words between quotes, in order, ends trimmed of white space (Q3); never empty.
    case phrase(String)
    /// A modifier and its value (2.3).
    case filter(SearchFilter)
}

/// A stretch of the typed text in UTF-16 code units, the unit of `NSString`, `NSRange` and the field's caret.
package struct QueryTextSpan: Sendable, Hashable {
    /// The first code unit.
    package let start: Int
    /// The code unit after the last.
    package let end: Int

    /// A span; `end` is at least `start`.
    package init(start: Int, end: Int) {
        self.start = start
        self.end = max(start, end)
    }

    /// The number of code units.
    package var length: Int { end - start }

    /// The span as an `NSRange`.
    package var nsRange: NSRange { NSRange(location: start, length: length) }

    /// The characters of `text` the span covers; empty when the span lies outside `text`.
    package func slice(of text: String) -> String {
        let units = text.utf16
        guard start >= 0, end <= units.count,
            let lower = units.index(units.startIndex, offsetBy: start, limitedBy: units.endIndex),
            let upper = units.index(lower, offsetBy: length, limitedBy: units.endIndex)
        else {
            return ""
        }
        return String(units[lower..<upper]) ?? String(decoding: Array(units[lower..<upper]), as: UTF16.self)
    }
}

/// Something the parser read differently from the plain grammar, or could not use; data for the window and the
/// echo to programs, never an error (Q6).
package struct SearchDiagnostic: Sendable, Hashable {
    /// What happened.
    package let kind: SearchDiagnosticKind
    /// The text it concerns.
    package let span: QueryTextSpan

    /// A diagnostic.
    package init(kind: SearchDiagnosticKind, span: QueryTextSpan) {
        self.kind = kind
        self.span = span
    }
}

/// The kinds of `SearchDiagnostic`.
package enum SearchDiagnosticKind: Sendable, Hashable {
    /// A quote that is never closed: the phrase (or quoted value) runs to the end of the text.
    case unclosedQuote
    /// Quotes with nothing but white space between them: ignored.
    case emptyPhrase
    /// A `-` with nothing after it before a space or the end: ignored (Q2).
    case loneMinus
    /// An `OR` with no clause on one side: ignored.
    case danglingOr
    /// An `OR` right after another `OR`: the second is ignored.
    case repeatedOr
    /// `bu*`: fewer than three scalars (one in CJK) before the `*`; read as the word `bu*` (M15, S9).
    case prefixTooShort
    /// `from:` with nothing after the colon: read as the word `from:` (Q4).
    case modifierWithoutValue(SearchModifier)
    /// `to:`, `creator:`, `is:saved` or `has:star`: modifiers Fabric does not have, read as words (Q13).
    case unsupportedModifier(UnsupportedModifier)
    /// A known modifier whose value is none of the forms it takes (`before:someday`, `has:sparkles`): an
    /// unresolved filter, and the search returns no messages (Q6, Q12).
    case unreadableValue(SearchModifier)
}

/// Slack's modifiers that Fabric does not have (Q13), each read as text with a hint for the suggestions panel.
package enum UnsupportedModifier: String, Sendable, Hashable, CaseIterable {
    /// `to:`: use `with:` or `mentions:`.
    case to
    /// `creator:`: Fabric has no canvases.
    case creator
    /// `is:saved`: Fabric has no saved messages.
    case isSaved
    /// `has:star`: as `is:saved`.
    case hasStar
}
