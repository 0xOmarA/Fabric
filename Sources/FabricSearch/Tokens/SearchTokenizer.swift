/// The kinds of blind token, each hashed under its own tag so a word, a trigram, a CJK n-gram and a room ID with
/// the same characters never share a hash (DC 14.3 "Hash").
enum SearchTokenKind: UInt8, Sendable, Hashable, CaseIterable {
    /// A maximal run of word scalars.
    case word = 1
    /// Three consecutive scalars of the normalised text, spaces and punctuation included.
    case trigram = 2
    /// One CJK scalar, or two adjacent ones.
    case cjk = 3
    /// The room a document belongs to.
    case room = 4
}

/// One plaintext token before hashing: its kind and its UTF-8 bytes.
struct SearchToken: Sendable, Hashable {
    /// The kind, which becomes the hash's tag byte.
    let kind: SearchTokenKind
    /// The token's UTF-8 bytes.
    let bytes: [UInt8]

    /// The message the blind hash authenticates: the tag byte, then the token.
    var message: [UInt8] { [kind.rawValue] + bytes }
}

/// Splits normalised text into the plaintext tokens of DC 14.3: word tokens, trigrams over the whole text, and
/// CJK unigrams and bigrams.
///
/// The input is always `SearchNormalizer.normalize`'s output; the tokens of one document are de-duplicated before
/// hashing. A query term uses the same pieces (`QueryPlanner`): trigrams for terms of three or more scalars, a CJK
/// unigram or bigram for one- or two-scalar CJK terms, word tokens for other short terms.
///
/// ```swift
/// let tokens = SearchTokenizer.documentTokens(of: SearchNormalizer.normalize("c++20 rocks"))
/// ```
enum SearchTokenizer {
    /// Every distinct token of a document's normalised text.
    static func documentTokens(of normalized: String) -> Set<SearchToken> {
        let scalars = Array(normalized.unicodeScalars)
        var tokens = Set<SearchToken>()
        for word in wordRuns(of: scalars) {
            tokens.insert(SearchToken(kind: .word, bytes: utf8(of: word)))
        }
        for trigram in trigrams(of: scalars) {
            tokens.insert(SearchToken(kind: .trigram, bytes: trigram))
        }
        for gram in cjkGrams(of: scalars) {
            tokens.insert(SearchToken(kind: .cjk, bytes: gram))
        }
        return tokens
    }

    /// The UTF-8 bytes of every window of three consecutive scalars.
    static func trigrams(of scalars: [Unicode.Scalar]) -> [[UInt8]] {
        guard scalars.count >= 3 else {
            return []
        }
        return (0...(scalars.count - 3)).map { start in utf8(of: scalars[start..<(start + 3)]) }
    }

    /// The maximal runs of word scalars (letters, numbers, marks, private use), CJK scalars included.
    static func wordRuns(of scalars: [Unicode.Scalar]) -> [ArraySlice<Unicode.Scalar>] {
        runs(of: scalars) { ScalarClass($0).isWord }
    }

    /// The UTF-8 bytes of every CJK scalar and of every adjacent pair inside a run of CJK scalars.
    static func cjkGrams(of scalars: [Unicode.Scalar]) -> [[UInt8]] {
        runs(of: scalars) { ScalarClass($0) == .cjk }.flatMap { run -> [[UInt8]] in
            let unigrams = run.map { utf8(of: [$0]) }
            let bigrams = zip(run, run.dropFirst()).map { utf8(of: [$0, $1]) }
            return unigrams + bigrams
        }
    }

    /// The UTF-8 bytes of some scalars.
    static func utf8<Scalars: Sequence<Unicode.Scalar>>(of scalars: Scalars) -> [UInt8] {
        var bytes: [UInt8] = []
        for scalar in scalars {
            bytes.append(contentsOf: scalar.utf8)
        }
        return bytes
    }

    /// The maximal runs of scalars satisfying `belongs`.
    private static func runs(of scalars: [Unicode.Scalar], where belongs: (Unicode.Scalar) -> Bool)
        -> [ArraySlice<Unicode.Scalar>]
    {
        var result: [ArraySlice<Unicode.Scalar>] = []
        var start: Int?
        for (index, scalar) in scalars.enumerated() {
            switch (belongs(scalar), start) {
            case (true, .none):
                start = index
            case (false, .some(let open)):
                result.append(scalars[open..<index])
                start = nil
            case (true, .some), (false, .none):
                continue
            }
        }
        if let open = start {
            result.append(scalars[open..<scalars.count])
        }
        return result
    }
}
