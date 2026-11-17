/// A change to the field's text: the new text and where the changed clause now stands (the caret goes to its end).
package struct QueryTextEdit: Sendable, Hashable {
    /// The whole new text.
    package let text: String
    /// The changed or added clause in `text`; empty, at the place of removal, for a removal.
    package let span: QueryTextSpan

    /// An edit.
    package init(text: String, span: QueryTextSpan) {
        self.text = text
        self.span = span
    }
}

/// The filter row's edits (Q9, S14): each rewrites only the stretch of the person's text that holds the clause it
/// concerns, and leaves every other character as typed.
///
/// ```swift
/// let edit = query.replacingClause(at: index, with: Clause(from: .userID("@ann:example.org")))
/// field.stringValue = edit.text
/// ```
extension ParsedSearchQuery {
    /// The text with the clause at `index` written as `meaning` in canonical form; nil when there is no such
    /// clause. A space is added after it only where the old clause was glued to the next one (`"a"b`).
    package func replacingClause(at index: SearchClauseIndex, with meaning: SearchClauseMeaning) -> QueryTextEdit? {
        guard let clause = clause(at: index) else {
            return nil
        }
        let units = Array(text.utf16)
        let glued = clause.span.end < units.count && !Self.isSpace(unitAt: clause.span.end, in: units)
        let written = meaning.canonicalText + (glued ? " " : "")
        let new = Self.splice(units, replacing: clause.span, with: written)
        let end = clause.span.start + meaning.canonicalText.utf16.count
        return QueryTextEdit(text: new, span: QueryTextSpan(start: clause.span.start, end: end))
    }

    /// The text without the clause at `index`; nil when there is no such clause. In an OR group the clause goes
    /// with the `OR` that joined it; alone, it goes with the white space after it (before it, at the end). Where
    /// that would bring two clauses together with nothing between them (`x "a"b` without `"a"`), one space stays.
    package func removingClause(at index: SearchClauseIndex) -> QueryTextEdit? {
        guard let clause = clause(at: index) else {
            return nil
        }
        let units = Array(text.utf16)
        let group = groups[index.group].clauses
        let removed: QueryTextSpan
        if group.count > 1 {
            removed = index.position == 0
                ? QueryTextSpan(start: clause.span.start, end: group[1].span.start)
                : QueryTextSpan(start: group[index.position - 1].span.end, end: clause.span.end)
        } else if clause.span.end < units.count, !Self.isSpace(unitAt: clause.span.end, in: units) {
            removed = clause.span
        } else {
            var end = clause.span.end
            while end < units.count, Self.isSpace(unitAt: end, in: units) {
                end += 1
            }
            var start = clause.span.start
            if end == clause.span.end {
                while start > 0, Self.isSpace(unitAt: start - 1, in: units) {
                    start -= 1
                }
            }
            removed = QueryTextSpan(start: start, end: end)
        }
        let joins = removed.start > 0 && removed.end < units.count && !Self.isSpace(unitAt: removed.start - 1, in: units)
            && !Self.isSpace(unitAt: removed.end, in: units)
        return QueryTextEdit(
            text: Self.splice(units, replacing: removed, with: joins ? " " : ""), span: QueryTextSpan(start: removed.start, end: removed.start))
    }

    /// The text with `meaning` added as a clause of its own, normally at the end. Two cases keep the person's
    /// text as typed and its meaning as it was: when the text ends inside an unclosed quote, which would swallow
    /// anything after it, the clause goes before the group that holds the quote (`x "plan` becomes
    /// `x from:@ann "plan`); and trailing `OR`s that join nothing stay after the new clause, so they still join
    /// nothing (`a OR` becomes `a from:@ann OR`).
    package func appending(_ meaning: SearchClauseMeaning) -> QueryTextEdit {
        let units = Array(text.utf16)
        let lastEnd = groups.last?.span.end ?? 0
        let unclosed = diagnostics.last { $0.kind == .unclosedQuote && $0.span.end == units.count }
        let trailingOr = !groups.isEmpty && diagnostics.contains { $0.kind == .danglingOr && $0.span.start >= lastEnd }
        let at: Int
        if let unclosed, let group = groups.last(where: { $0.span.start <= unclosed.span.start && unclosed.span.start < $0.span.end }) {
            at = group.span.start
        } else if trailingOr {
            at = lastEnd
        } else if let unclosed {
            at = unclosed.span.start
        } else {
            at = units.count
        }
        let canonical = meaning.canonicalText
        let before = at > 0 && !Self.isSpace(unitAt: at - 1, in: units) ? " " : ""
        let after = at < units.count && !Self.isSpace(unitAt: at, in: units) ? " " : ""
        let new = Self.splice(units, replacing: QueryTextSpan(start: at, end: at), with: before + canonical + after)
        let start = at + before.utf16.count
        return QueryTextEdit(text: new, span: QueryTextSpan(start: start, end: start + canonical.utf16.count))
    }

    /// `units` with `span` replaced by `replacement`.
    private static func splice(_ units: [UInt16], replacing span: QueryTextSpan, with replacement: String) -> String {
        let result = Array(units[..<span.start]) + Array(replacement.utf16) + Array(units[span.end...])
        return String(decoding: result, as: UTF16.self)
    }

    /// Whether the UTF-16 unit at `offset` is white space (white space is always one unit).
    private static func isSpace(unitAt offset: Int, in units: [UInt16]) -> Bool {
        guard let scalar = Unicode.Scalar(units[offset]) else {
            return false
        }
        return SearchQueryParsing.isSpace(scalar)
    }
}
