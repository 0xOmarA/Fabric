internal import FabricCore

/// One term of a query after parsing and normalisation: the substring every result must contain.
struct SearchTerm: Sendable, Hashable {
    /// The normalised term; a phrase keeps its inner single spaces.
    let normalized: String
}

/// Splits query text into terms (DC 14.5 "Parse"): whitespace separates terms, and a double-quoted span is one
/// phrase term. Nothing from the input becomes FTS syntax: operators, column filters, `*`, `NEAR`, colons and an
/// unmatched quote are ordinary characters of a term (SEARCH-03).
///
/// ```swift
/// QueryParser.terms(of: #"say "hello world" a:b"#)   // ["say", "hello world", "a:b"]
/// ```
enum QueryParser {
    /// The normalised, de-duplicated terms of `text`, in input order; terms that normalise to nothing are dropped.
    static func terms(of text: String) -> [SearchTerm] {
        var raw: [String] = []
        var current = ""
        var phrase = false
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\"", phrase || characters[(index + 1)...].contains("\"") {
                raw.append(current)
                current = ""
                phrase.toggle()
            } else if character.isWhitespace, !phrase {
                raw.append(current)
                current = ""
            } else {
                current.append(character)
            }
            index += 1
        }
        raw.append(current)
        var seen = Set<String>()
        return raw.map(SearchNormalizer.normalize).filter { !$0.isEmpty && seen.insert($0).inserted }.map(SearchTerm.init)
    }
}

/// The FTS5 plan of a query (DC 14.5 "Plan"): each term's tokens, and the MATCH expression that ANDs their
/// hashes, each a double-quoted FTS5 string, plus `AND (r1 OR ... OR rn)` over a scope's room tokens.
struct QueryPlan: Sendable {
    /// Every term, each required as a substring by the post-filter.
    let terms: [SearchTerm]
    /// What the index can answer.
    let match: QueryMatch
}

/// Whether the index can produce candidates for a query.
enum QueryMatch: Sendable, Equatable {
    /// Candidates come from this MATCH expression.
    case expression(String)
    /// No term yields an index token (only punctuation of one or two characters, or no term at all): the query
    /// has no results, because Fabric never scans every document.
    case unanswerable
}

/// Builds `QueryPlan`s.
///
/// A term of three or more scalars contributes trigram hashes (at most `trigramLimit`, spread over the term:
/// every match still passes the post-filter, and fewer postings make the intersection cheaper); a one- or
/// two-scalar CJK term its unigram or bigram hash; another one- or two-scalar term the word hashes of its word
/// runs, so such a term matches whole words only.
///
/// ```swift
/// let plan = QueryPlanner(blind: blind).plan(text, scope: [roomToken])
/// ```
struct QueryPlanner: Sendable {
    /// The most trigram hashes one term contributes.
    static let trigramLimit = 16

    /// The hasher under the store's search key.
    let blind: BlindTokenizer

    /// The plan of `text`, restricted to the rooms whose tokens are `roomTokens` (empty for the whole account).
    func plan(_ text: String, roomTokens: [BlindToken]) -> QueryPlan {
        let terms = QueryParser.terms(of: text)
        var hashes: [BlindToken] = []
        var seen = Set<BlindToken>()
        for term in terms {
            for token in blind.hash(Self.tokens(of: term)) {
                if seen.insert(token).inserted {
                    hashes.append(token)
                }
            }
        }
        guard !hashes.isEmpty else {
            return QueryPlan(terms: terms, match: .unanswerable)
        }
        var expression = hashes.map(\.quoted).joined(separator: " AND ")
        if !roomTokens.isEmpty {
            expression += " AND (" + roomTokens.sorted().map(\.quoted).joined(separator: " OR ") + ")"
        }
        return QueryPlan(terms: terms, match: .expression(expression))
    }

    /// The plaintext tokens one term contributes to the match.
    static func tokens(of term: SearchTerm) -> [SearchToken] {
        let scalars = Array(term.normalized.unicodeScalars)
        if scalars.count >= 3 {
            return spread(SearchTokenizer.trigrams(of: scalars)).map { SearchToken(kind: .trigram, bytes: $0) }
        }
        if scalars.allSatisfy({ ScalarClass($0) == .cjk }) {
            return [SearchToken(kind: .cjk, bytes: SearchTokenizer.utf8(of: scalars))]
        }
        return SearchTokenizer.wordRuns(of: scalars).map { SearchToken(kind: .word, bytes: SearchTokenizer.utf8(of: $0)) }
    }

    /// At most `trigramLimit` distinct trigrams, the first and last always included, the rest evenly spaced.
    private static func spread(_ trigrams: [[UInt8]]) -> [[UInt8]] {
        var seen = Set<[UInt8]>()
        var distinct: [[UInt8]] = []
        for trigram in trigrams {
            if seen.insert(trigram).inserted {
                distinct.append(trigram)
            }
        }
        guard distinct.count > trigramLimit else {
            return distinct
        }
        var spread: [[UInt8]] = []
        let last = distinct.count - 1
        for step in 0..<trigramLimit {
            spread.append(distinct[step * last / (trigramLimit - 1)])
        }
        return spread
    }
}

/// The post-filter (DC 14.5): a candidate is a hit only when its normalised text holds every term as a
/// substring, phrases as contiguous substrings. Hash collisions and trigram co-occurrence without adjacency
/// end here.
///
/// Substrings are compared as UTF-8 bytes, which for two normalised strings is substring by Unicode scalar, the
/// unit trigrams use; comparing `Character`s would refuse a term that ends inside a grapheme cluster although its
/// trigrams match.
enum PostFilter {
    /// Whether `normalizedText` contains every term.
    static func matches(_ normalizedText: String, terms: [SearchTerm]) -> Bool {
        let text = Array(normalizedText.utf8)
        return !terms.isEmpty && terms.allSatisfy { term in text.firstRange(of: Array(term.normalized.utf8)) != nil }
    }
}

/// Query planning reads the user's text through `SearchTextAccess`, the one file allowed to open it.
extension UserText {
    /// The text's characters for planning a query (`SearchTextAccess`).
    var searchCharacters: String { SearchTextAccess.characters(of: self) }
}
