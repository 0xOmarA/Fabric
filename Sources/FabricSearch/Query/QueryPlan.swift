internal import FabricCore

/// One term of a query after parsing and normalisation, and how it must appear in a message (DC 14.5 "Post-filter").
struct SearchTerm: Sendable, Hashable {
    /// The normalised term; a phrase keeps its inner single spaces.
    let normalized: String
    /// How it was written.
    let form: TermForm
    /// Where in a message's words the term may match.
    let matching: TermMatching

    /// A term of `normalized` text, written as a plain word or as a quoted phrase.
    init(normalized: String, form: TermForm = .word) {
        self.normalized = normalized
        self.form = form
        matching = TermMatching(Array(normalized.unicodeScalars), form: form)
    }
}

/// How a term was written in the query.
enum TermForm: Sendable, Hashable {
    /// Unquoted.
    case word
    /// Inside a pair of double quotes.
    case phrase
}

/// Where a term may match in a message's normalised text (DC 14.5 "Post-filter"; spec M9, M17, M20, M22, M24).
enum TermMatching: Sendable, Hashable {
    /// Its characters in sequence anywhere (M20): a term of Han or Kana only, or of three or more characters holding a
    /// script written without spaces (Han, Kana, Thai, Lao, Myanmar, Khmer), where a word's beginning cannot be seen.
    /// (A Thai term of one or two characters stays whole-word: the index holds no unigrams for Thai.)
    case sequence
    /// Whole words only: a quoted phrase ("whole words in order") or a term of one or two characters of an alphabet
    /// (M17), so one letter never finds every message that holds the letter (M24).
    case wholeWords
    /// The beginning of a word: "search" finds "search", "searches" and "searching", never "research" (M9). A Hangul
    /// term of any length too: Korean is written with spaces and particles attach to a word's end, so `학교` finds
    /// "학교에서" and not "대학교" (M22).
    case wordBeginning

    /// The matching of a term of `scalars` written in `form`.
    init(_ scalars: [Unicode.Scalar], form: TermForm) {
        let hanOrKana = scalars.allSatisfy { ScalarClass($0) == .cjk && !WordEdge.isHangul($0) }
        if hanOrKana || (scalars.count >= 3 && scalars.contains(where: WordEdge.isUnspaced)) {
            self = .sequence
        } else if form == .phrase {
            self = .wholeWords
        } else if scalars.count >= 3 || scalars.contains(where: WordEdge.isHangul) {
            self = .wordBeginning
        } else {
            self = .wholeWords
        }
    }
}

/// Splits query text into terms (DC 14.5 "Parse"): whitespace separates terms, and a double-quoted span is one
/// phrase term. Nothing from the input becomes FTS syntax: operators, column filters, `*`, `NEAR`, colons and an
/// unmatched quote are ordinary characters of a term (SEARCH-03).
///
/// ```swift
/// QueryParser.terms(of: #"say "hello world" a:b"#)   // ["say", "hello world" (a phrase), "a:b"]
/// ```
enum QueryParser {
    /// The normalised, de-duplicated terms of `text`, in input order; terms that normalise to nothing are dropped.
    static func terms(of text: String) -> [SearchTerm] {
        var seen = Set<SearchTerm>()
        return pieces(of: text).map { SearchTerm(normalized: SearchNormalizer.normalize($0.text), form: $0.form) }
            .filter { !$0.normalized.isEmpty && seen.insert($0).inserted }
    }

    /// The terms of `text` as written, phrases unquoted, in input order, empty ones included.
    static func pieces(of text: String) -> [(text: String, form: TermForm)] {
        var raw: [(text: String, form: TermForm)] = []
        var current = ""
        var phrase = false
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\"", phrase || characters[(index + 1)...].contains("\"") {
                raw.append((current, phrase ? .phrase : .word))
                current = ""
                phrase.toggle()
            } else if character.isWhitespace, !phrase {
                raw.append((current, .word))
                current = ""
            } else {
                current.append(character)
            }
            index += 1
        }
        raw.append((current, .word))
        return raw
    }
}

/// The two groups a query's results come in, in this order (DC 14.5 "Order"): first the messages in which every
/// term is a whole word, newest first; then the messages in which a term only begins a word, newest first.
enum ResultGroup: Sendable, Hashable {
    /// Every term matched as a whole word (a term of a script without spaces always counts as whole).
    case wholeWords
    /// Every term matched, at least one only as a word's beginning.
    case wordBeginnings
}

/// The FTS5 plan of a query (DC 14.5 "Plan"): the terms, and one MATCH expression per result group, each the AND of
/// its terms' hashes, each a double-quoted FTS5 string, plus `AND (r1 OR ... OR rn)` over a scope's room tokens.
struct QueryPlan: Sendable {
    /// Every term, each required by the post-filter.
    let terms: [SearchTerm]
    /// The candidates of the whole-word group: every term's word hashes (a term of a script without spaces, or one
    /// holding no word, keeps its trigram or CJK hashes). A message in which every term is whole holds every word of
    /// every term as one of its own words, so these candidates hold every such message.
    let wholeWords: QueryMatch
    /// The candidates of the word-beginning group: every term's trigram hashes (one- or two-character terms their word
    /// or CJK hashes, as before). `.unanswerable` when no term matches at a word's beginning, so the group is empty.
    let wordBeginnings: QueryMatch

    /// The candidates of `group`.
    func match(of group: ResultGroup) -> QueryMatch {
        switch group {
        case .wholeWords: wholeWords
        case .wordBeginnings: wordBeginnings
        }
    }
}

/// Whether the index can produce candidates for a query.
enum QueryMatch: Sendable, Equatable {
    /// Candidates come from this MATCH expression.
    case expression(String)
    /// No term yields an index token (only punctuation of one or two characters, or no term at all), or the group
    /// cannot hold a result: no candidates, because Fabric never scans every document.
    case unanswerable
}

/// Builds `QueryPlan`s.
///
/// A term of three or more scalars contributes trigram hashes to the word-beginning group (at most `trigramLimit`,
/// spread over the term: every match still passes the post-filter, and fewer postings make the intersection cheaper)
/// and its words' hashes to the whole-word group; a one- or two-scalar CJK term its unigram or bigram hash to both;
/// another one- or two-scalar term the word hashes of its word runs to both, so such a term matches whole words only.
///
/// ```swift
/// let plan = QueryPlanner(blind: blind).plan(text, roomTokens: [roomToken])
/// ```
struct QueryPlanner: Sendable {
    /// The most trigram hashes one term contributes.
    static let trigramLimit = 16

    /// The hasher under the store's search key.
    let blind: BlindTokenizer

    /// The plan of `text`, restricted to the rooms whose tokens are `roomTokens` (empty for the whole account).
    func plan(_ text: String, roomTokens: [BlindToken]) -> QueryPlan {
        let terms = QueryParser.terms(of: text)
        let whole = match(of: terms.map(Self.wholeWordTokens(of:)), roomTokens: roomTokens)
        guard terms.contains(where: { $0.matching == .wordBeginning }) else {
            return QueryPlan(terms: terms, wholeWords: whole, wordBeginnings: .unanswerable)
        }
        return QueryPlan(terms: terms, wholeWords: whole, wordBeginnings: match(of: terms.map(Self.tokens(of:)), roomTokens: roomTokens))
    }

    /// The MATCH expression over every hash of `tokens` and the scope's room tokens.
    private func match(of tokens: [[SearchToken]], roomTokens: [BlindToken]) -> QueryMatch {
        var hashes: [BlindToken] = []
        var seen = Set<BlindToken>()
        for token in blind.hash(tokens.flatMap(\.self)) where seen.insert(token).inserted {
            hashes.append(token)
        }
        guard !hashes.isEmpty else {
            return .unanswerable
        }
        var expression = hashes.map(\.quoted).joined(separator: " AND ")
        if !roomTokens.isEmpty {
            expression += " AND (" + roomTokens.sorted().map(\.quoted).joined(separator: " OR ") + ")"
        }
        return .expression(expression)
    }

    /// The plaintext tokens one term contributes to the word-beginning match: the tokens any occurrence of the term
    /// leaves in a document.
    static func tokens(of term: SearchTerm) -> [SearchToken] {
        let scalars = Array(term.normalized.unicodeScalars)
        if scalars.count >= 3 {
            return spread(SearchTokenizer.trigrams(of: scalars)).map { SearchToken(kind: .trigram, bytes: $0) }
        }
        if scalars.allSatisfy({ ScalarClass($0) == .cjk }) {
            return [SearchToken(kind: .cjk, bytes: SearchTokenizer.utf8(of: scalars))]
        }
        return wordTokens(of: scalars)
    }

    /// The plaintext tokens one term contributes to the whole-word match: its words' tokens, which a whole occurrence
    /// leaves as words of the document; a term of a script without spaces, or one that holds no word, keeps `tokens`.
    static func wholeWordTokens(of term: SearchTerm) -> [SearchToken] {
        let scalars = Array(term.normalized.unicodeScalars)
        let words = wordTokens(of: scalars)
        switch term.matching {
        case .sequence:
            return tokens(of: term)
        case .wholeWords, .wordBeginning:
            return words.isEmpty ? tokens(of: term) : words
        }
    }

    /// The word tokens of the word runs of `scalars`.
    private static func wordTokens(of scalars: [Unicode.Scalar]) -> [SearchToken] {
        SearchTokenizer.wordRuns(of: scalars).map { SearchToken(kind: .word, bytes: SearchTokenizer.utf8(of: $0)) }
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

/// The post-filter (DC 14.5): a candidate is a hit only when its normalised text holds every term where the term's
/// `TermMatching` allows it, and the hit's group is whole words when every term is whole. Hash collisions, trigrams
/// that co-occur without adjacency and occurrences inside another word end here.
///
/// Texts and terms are compared as Unicode scalars of the normalised form, the unit trigrams use; comparing
/// `Character`s would refuse a term that ends inside a grapheme cluster although its trigrams match.
enum PostFilter {
    /// The group a message of `normalizedText` belongs to for `terms`, or nil when it is no hit.
    static func group(of normalizedText: String, terms: [SearchTerm]) -> ResultGroup? {
        guard !terms.isEmpty else {
            return nil
        }
        let text = Array(normalizedText.unicodeScalars)
        var group = ResultGroup.wholeWords
        for term in terms {
            switch WordMatch.find(Array(term.normalized.unicodeScalars), matching: term.matching, in: text) {
            case .whole:
                continue
            case .beginning:
                group = .wordBeginnings
            case nil:
                return nil
            }
        }
        return group
    }

    /// Whether `normalizedText` holds every term.
    static func matches(_ normalizedText: String, terms: [SearchTerm]) -> Bool {
        group(of: normalizedText, terms: terms) != nil
    }
}

/// How a term occurs in a text: the best occurrence found.
enum Occurrence: Sendable, Equatable {
    /// As whole words: at a word's beginning and at a word's end.
    case whole
    /// At a word's beginning only.
    case beginning
}

/// Finds a term in a text under its `TermMatching` (DC 14.5 "Post-filter"), over normalised scalars, and gives the
/// ranges to mark in a shown text by the same rule.
///
/// The edges of "whole" are the tokenizer's (`ScalarClass.isWord`), so a whole occurrence leaves every word of the
/// term as a word token of the document: the whole-word group's candidates can never miss one of its hits. A word's
/// beginning also follows a scalar of a script without spaces ("api" in "中文api").
enum WordMatch {
    /// The best occurrence of `term` in `text`, or nil when it does not occur where `matching` allows.
    static func find(_ term: [Unicode.Scalar], matching: TermMatching, in text: [Unicode.Scalar]) -> Occurrence? {
        var found: Occurrence?
        for start in starts(of: term, in: text) {
            switch occurrence(term, matching: matching, at: start, in: text) {
            case .whole?:
                return .whole
            case .beginning?:
                found = .beginning
            case nil:
                continue
            }
        }
        return found
    }

    /// How the occurrence of `term` at `start` of `text` counts under `matching`, or nil when it does not count.
    static func occurrence(_ term: [Unicode.Scalar], matching: TermMatching, at start: Int, in text: [Unicode.Scalar]) -> Occurrence? {
        let end = start + term.count
        return occurrence(term, matching: matching, before: start > 0 ? text[start - 1] : nil, after: end < text.count ? text[end] : nil)
    }

    /// How an occurrence of `term` between the scalars `before` and `after` (nil at an end of the text) counts under
    /// `matching`, or nil when it does not count.
    static func occurrence(_ term: [Unicode.Scalar], matching: TermMatching, before: Unicode.Scalar?, after: Unicode.Scalar?) -> Occurrence? {
        let whole = WordEdge.opens(term, after: before, unspacedCounts: false) && WordEdge.closes(term, before: after)
        switch matching {
        case .sequence:
            return .whole
        case .wholeWords:
            return whole ? .whole : nil
        case .wordBeginning:
            if whole {
                return .whole
            }
            return WordEdge.opens(term, after: before, unspacedCounts: true) ? .beginning : nil
        }
    }

    /// Every index of `text` where `term` starts.
    static func starts(of term: [Unicode.Scalar], in text: [Unicode.Scalar]) -> [Int] {
        guard !term.isEmpty, term.count <= text.count else {
            return []
        }
        var result: [Int] = []
        for start in 0...(text.count - term.count) where text[start] == term[0] {
            var index = 1
            while index < term.count, text[start + index] == term[index] {
                index += 1
            }
            if index == term.count {
                result.append(start)
            }
        }
        return result
    }
}

/// The edges of words, as the tokenizer draws them (`ScalarClass.isWord`).
enum WordEdge {
    /// Whether `term` placed after the scalar `before` (nil at the text's start) begins a word: the text starts there,
    /// `before` is not a word scalar, or the term itself starts with one that is not (".swift", "#general", "-1234").
    /// With `unspacedCounts`, a scalar of a script without spaces before it also ends the word before ("中文api").
    static func opens(_ term: [Unicode.Scalar], after before: Unicode.Scalar?, unspacedCounts: Bool) -> Bool {
        guard let before, let first = term.first, ScalarClass(first).isWord else {
            return true
        }
        return !ScalarClass(before).isWord || (unspacedCounts && isUnspaced(before))
    }

    /// Whether `term` placed before the scalar `after` (nil at the text's end) ends a word: the text ends there,
    /// `after` is not a word scalar, or the term itself ends with one that is not.
    static func closes(_ term: [Unicode.Scalar], before after: Unicode.Scalar?) -> Bool {
        guard let after, let last = term.last, ScalarClass(last).isWord else {
            return true
        }
        return !ScalarClass(after).isWord
    }

    /// Whether `scalar` belongs to a script written without spaces between words: Han and Kana (the tokenizer's CJK
    /// class without Hangul), Thai, Lao, Myanmar and Khmer.
    static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        if ScalarClass(scalar) == .cjk {
            return !isHangul(scalar)
        }
        switch scalar.value {
        case 0x0E00...0x0E7F,  // Thai
            0x0E80...0x0EFF,  // Lao
            0x1000...0x109F,  // Myanmar
            0x1780...0x17FF:  // Khmer
            return true
        default:
            return false
        }
    }

    /// Whether `scalar` is Hangul, which the tokenizer indexes with the CJK scalars but which is written with spaces.
    static func isHangul(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F, 0xAC00...0xD7AF, 0xD7B0...0xD7FF: true
        default: false
        }
    }
}

/// Query planning reads the user's text through `SearchTextAccess`, the one file allowed to open it.
extension UserText {
    /// The text's characters for planning a query (`SearchTextAccess`).
    package var searchCharacters: String { SearchTextAccess.characters(of: self) }
}
