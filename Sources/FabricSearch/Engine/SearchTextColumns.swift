/// What the writer hands FTS5's tokenizer `fabric` (FabricSQLite's `FTS5Bridge`): the two column texts of one row of
/// `search_text` (search engine options 4.3, 4.4).
///
/// Column `t` lists a message's tokens in position order, separated by U+001F; every token after the first of its
/// position starts with U+001D, so the tokenizer gives it the same position (`FTS5_TOKEN_COLOCATED`). Column `f` lists
/// the field tokens, one per position. The analyser's positions must be dense (0, 1, 2, …): FTS5 numbers positions by
/// the tokens it is given, so a gap would shift every later position and break closeness.
///
/// ```swift
/// let row = try SearchTextColumns.text(analyzer.document(text))   // bound as search_text.t
/// let fields = SearchTextColumns.fields(record.fieldTokens)        // bound as search_text.f
/// ```
package enum SearchTextColumns {
    /// U+001F: between tokens.
    static let separator: Character = "\u{1F}"
    /// U+001D: before a token that shares the previous token's position.
    static let colocated: Character = "\u{1D}"

    /// Column `t` for `tokens`. The first token of each position is its `word` token when there is one, so a phrase
    /// of words lines up with the written text.
    package static func text(_ tokens: [IndexToken]) throws(SearchTextColumnError) -> String {
        let ordered = tokens.enumerated().sorted { lhs, rhs in
            if lhs.element.position != rhs.element.position {
                return lhs.element.position < rhs.element.position
            }
            let lhsWord = lhs.element.mark == .word
            let rhsWord = rhs.element.mark == .word
            return lhsWord != rhsWord ? lhsWord : lhs.offset < rhs.offset
        }.map(\.element)
        var output = ""
        var expected: Int32 = 0
        var previous: Int32?
        for token in ordered {
            try check(token.stored)
            if token.position == previous {
                output.append(separator)
                output.append(colocated)
            } else {
                guard token.position == expected else {
                    throw .positionsNotDense(expected: expected, found: token.position)
                }
                if previous != nil {
                    output.append(separator)
                }
                previous = token.position
                expected += 1
            }
            output.append(token.stored)
        }
        return output
    }

    /// Column `f` for `fields`, each at a position of its own.
    package static func fields(_ fields: [FieldToken]) -> String {
        fields.map(\.stored).joined(separator: String(separator))
    }

    /// One token's stored text as the query side writes it: a quoted FTS5 string, quotes doubled, so no user text is
    /// ever FTS5 syntax (SEARCH-03).
    package static func quoted(_ stored: String) -> String {
        "\"" + stored.split(separator: "\"", omittingEmptySubsequences: false).joined(separator: "\"\"") + "\""
    }

    /// Tokens joined for an FTS5 phrase: the tokenizer cuts the quoted string back into them.
    package static func phrase(_ stored: [String]) -> String {
        quoted(stored.joined(separator: String(separator)))
    }

    /// Refuses a token the tokenizer would cut wrongly: empty, or holding a separator or the colocation mark.
    private static func check(_ stored: String) throws(SearchTextColumnError) {
        guard !stored.isEmpty else {
            throw .emptyToken
        }
        guard !stored.contains(separator), !stored.contains(colocated) else {
            throw .controlCharacter
        }
    }
}

/// Why a token list cannot become column `t`.
package enum SearchTextColumnError: Error, Equatable {
    /// A position is missing: `expected` was next, `found` came.
    case positionsNotDense(expected: Int32, found: Int32)
    /// A token is empty.
    case emptyToken
    /// A token holds U+001D or U+001F, which the analyser must never produce.
    case controlCharacter
}
