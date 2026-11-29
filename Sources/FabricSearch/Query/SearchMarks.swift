internal import Foundation

/// Which rule marks the matched words of a shown text (DESIGN.md 3.6.3; DC 14.5 "Render").
package enum SearchMarkRule: Sendable, Equatable {
    /// A message's text: each term where the message search matched it (`TermMatching`): a word's beginning, a whole
    /// word for a term of one or two characters or a quoted phrase, anywhere in a script written without spaces. A
    /// word the term begins is marked whole, in the form the message has it ("search" marks "Searching"), as a result
    /// card marks the engine's matched words and as Slack's results mark the word that matched (H4, DECISIONS.md).
    case message
    /// A conversation's or a person's name: every term at a word's beginning, whatever its length, as the room and
    /// people directories match it (DC 14.6). Only the typed part is marked ("search" marks "Search" of "Searchlight
    /// crew"), as Slack's switcher marks the letters typed.
    case name
}

/// The ranges of a shown text that a query's terms match, for the `searchMatchFill` behind matched characters: what is
/// marked is what matched, from a word's beginning, never a fragment inside another word ("search" marks nothing in
/// "research", "a" marks the word "a" and not every letter a); in a message the whole word the term begins.
///
/// The shown text is not normalised, so each term is found case- and diacritic-insensitively and its edges are judged
/// on the shown scalars around it by `WordEdge`, the post-filter's rule.
///
/// ```swift
/// SearchMarks.ranges(in: "Research on search", query: "search", rule: .message)   // the second word only
/// ```
package enum SearchMarks {
    /// The marks of `query` as typed: each term as written, a phrase in its double quotes, terms that normalise to
    /// nothing or repeat an earlier one left out. Joined with spaces they parse back to the same terms (`ranges`).
    ///
    /// ```swift
    /// SearchMarks.marks(of: #"Plans "for Q3" plans"#)   // ["Plans", "\"for Q3\""]
    /// ```
    package static func marks(of query: String) -> [String] {
        var seen = Set<SearchTerm>()
        return QueryParser.pieces(of: query).compactMap { piece in
            let term = SearchTerm(normalized: SearchNormalizer.normalize(piece.text), form: piece.form)
            guard !term.normalized.isEmpty, seen.insert(term).inserted else {
                return nil
            }
            switch piece.form {
            case .word: return piece.text
            case .phrase: return "\"" + piece.text + "\""
            }
        }
    }

    /// The ranges of `text` matching a term of `query`, in text order.
    package static func ranges(in text: String, query: String, rule: SearchMarkRule) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        for term in QueryParser.terms(of: query) {
            let scalars = Array(term.normalized.unicodeScalars)
            let matching: TermMatching =
                switch rule {
                case .message: term.matching
                case .name: term.matching == .wholeWords && term.form == .word ? .wordBeginning : term.matching
                }
            var start = text.startIndex
            while start < text.endIndex,
                let found = text.range(of: term.normalized, options: [.caseInsensitive, .diacriticInsensitive], range: start..<text.endIndex)
            {
                let before = found.lowerBound > text.startIndex ? text.unicodeScalars[text.unicodeScalars.index(before: found.lowerBound)] : nil
                let after = found.upperBound < text.endIndex ? text.unicodeScalars[found.upperBound] : nil
                if let occurrence = WordMatch.occurrence(scalars, matching: matching, before: before, after: after) {
                    let end = rule == .message && occurrence == .beginning ? wordEnd(after: found.upperBound, in: text) : found.upperBound
                    ranges.append(found.lowerBound..<end)
                    start = end
                } else {
                    start = text.index(after: found.lowerBound)
                }
            }
        }
        return ranges.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// The end of the word a term ending at `end` of `text` began: past every word scalar after it, none of a script
    /// written without spaces (where a word has no edge to find, so the term alone is marked).
    static func wordEnd(after end: String.Index, in text: String) -> String.Index {
        let scalars = text.unicodeScalars
        guard end > scalars.startIndex, !WordEdge.isUnspaced(scalars[scalars.index(before: end)]) else {
            return end
        }
        var index = end
        while index < scalars.endIndex, ScalarClass(scalars[index]).isWord, !WordEdge.isUnspaced(scalars[index]) {
            index = scalars.index(after: index)
        }
        return index
    }
}
